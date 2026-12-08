`resetall
`timescale 1ns / 1ps
`default_nettype none

import rv32_pkg::*;

/**
* Trap unit — exception / interrupt entry + mret return.
*
* Combinational. Lives in execute; the execute stage holds the triggers
* stable for the one cycle a trap / mret / interrupt is taken (sync traps
* only fire in EX_IDLE, never mid-mem), so no flops are needed here. It
* consumes CSR taps (mtvec / mepc / mstatus / mip / mie) and the trap
* trigger / cause / tval / pc the execute stage resolved, and produces:
*
*   - redirect_valid_o / redirect_addr_o : the fetch target (mtvec vector
*     for traps/interrupts, mepc for mret). Execute merges this with the
*     normal branch redirect (trap/mret win; mutually exclusive in time).
*   - the CSR trap-write bundle (mepc / mcause / mtval / mstatus), driven
*     into the CSR file's dedicated trap-write ports (separate from the
*     csrrw RMW port). Each writes a different register, so all four can
*     fire in one cycle.
*   - int_pending_o : a machine interrupt is pending and enabled
*     (mstatus.MIE & (MEIP&MEIE | MSIP&MSIE | MTIP&MTIE)). Read by execute
*     to decide take_interrupt and to wake WFI halt.
*   - int_cause_o  : the resolved interrupt cause. Priority MEI > MSI > MTI
*     (RISC-V privileged spec order). Execute uses it as the mcause for the
*     interrupt entry.
*
* Priority (resolved by the execute stage before calling in):
*   sync trap > interrupt > mret  (a faulting instruction traps; an
*   interrupt is taken instead of retiring the next normal instruction;
*   mret returns only when neither traps nor interrupts fire).
*
* mcause: synchronous exceptions carry mcause[31]=0 (code in [30:0]);
* interrupts carry mcause[31]=1 (MSI code=3, MTI code=7, MEI code=11). The
* execute stage
* passes the fully-resolved cause_i (MCAUSE_* from the package) for sync
* traps, and takes int_cause_o for interrupts; this module forwards
* cause_i unchanged.
*
* mtvec MODE (mtvec[1:0]):
*   DIRECT   (00) -> all traps/interrupts to BASE = {mtvec[31:2],2'b00}.
*   VECTORED (01) -> interrupts to BASE + 4*code; sync exceptions to BASE.
*
* mstatus field semantics (RV32; linux-soc: M and U; S_MODE_EN adds S):
*   trap entry to M: MPIE<=MIE, MIE<=0, MPP<=current mode, mode<=M.
*   trap entry to S (S_MODE_EN, delegated via medeleg/mideleg from S or U):
*     SPIE<=SIE, SIE<=0, SPP<=current mode, mode<=S; sepc/scause/stval
*     written instead of mepc/mcause/mtval; target stvec.
*   mret: MIE<=MPIE, MPIE<=1, mode<=MPP, MPP<=00 (U); MPRV<=0 unless MPP=M
*         (S builds, and M + U builds with PMP).
*   sret: SIE<=SPIE, SPIE<=1, mode<=SPP, SPP<=0 (U); MPRV<=0.
*
* Interrupts (S_MODE_EN): pending = mip & mie. Bits not in mideleg are
* M-level, enabled when mode < M or MIE; delegated bits are S-level,
* enabled when mode = U, or mode = S and SIE, never in M. Any M-level
* interrupt outranks any S-level one; within a level the order is MEI, MSI,
* MTI, SEI, SSI, STI (priv. spec).
*
* MPP encoding is 2'b00=U, 2'b01=S, 2'b11=M; csr_regfile keeps it WARL.
* The current mode is priv_i (2 bits, PRIV_*).
*
* Naming: ports *_i/_o; internals no prefix.
*/

module trap_unit #(
    parameter int S_MODE_EN = 0,
    // PMP (rv32_pkg::PMP_N): mstatus.MPRV matters without S too (it selects
    // the privilege PMP checks M's loads and stores with), so mret clears it
    // on the way out of M as the spec requires. 0 = the pre-PMP behaviour of
    // the M + U core (MPRV is a plain stored bit there).
    parameter int PMP_N = rv32_pkg::PMP_N
) (
    // CSR taps (combinational reads from csr_regfile).
    input wire [XLEN-1:0] mtvec_i,
    input wire [XLEN-1:0] mepc_i,
    input wire [XLEN-1:0] mstatus_i,
    input wire [XLEN-1:0] mip_i,
    input wire [XLEN-1:0] mie_i,
    // S taps (S_MODE_EN; zero otherwise).
    input wire [XLEN-1:0] stvec_i,
    input wire [XLEN-1:0] sepc_i,
    input wire [XLEN-1:0] medeleg_i,
    input wire [XLEN-1:0] mideleg_i,

    // Current privilege, PRIV_U / PRIV_S / PRIV_M.
    input wire [1:0] priv_i,

    // Triggers, resolved by execute (mutually exclusive this cycle).
    input wire take_trap_i,       // sync exception entry
    input wire take_interrupt_i,  // async interrupt entry
    input wire mret_i,            // mret return
    input wire sret_i,            // sret return (S_MODE_EN)

    // Trap payload (execute-resolved). cause_i is the xcause value;
    // tval_i the xtval value; pc_i the xepc value (faulting instr for a
    // sync trap, the suppressed instr's pc for an interrupt, wfi.pc+4 for
    // a WFI-wake interrupt).
    input wire [XLEN-1:0] cause_i,
    input wire [XLEN-1:0] tval_i,
    input wire [XLEN-1:0] pc_i,

    // Redirect to fetch.
    output wire            redirect_valid_o,
    output wire [XLEN-1:0] redirect_addr_o,

    // CSR trap-write bundle (one cycle, each writes a distinct CSR).
    output wire            csr_we_mepc_o,
    output wire [XLEN-1:0] csr_d_mepc_o,
    output wire            csr_we_mcause_o,
    output wire [XLEN-1:0] csr_d_mcause_o,
    output wire            csr_we_mtval_o,
    output wire [XLEN-1:0] csr_d_mtval_o,
    output wire            csr_we_mstatus_o,
    output wire [XLEN-1:0] csr_d_mstatus_o,
    output wire            csr_we_sepc_o,
    output wire [XLEN-1:0] csr_d_sepc_o,
    output wire            csr_we_scause_o,
    output wire [XLEN-1:0] csr_d_scause_o,
    output wire            csr_we_stval_o,
    output wire [XLEN-1:0] csr_d_stval_o,

    // An enabled interrupt is ready to be taken (for execute).
    output wire int_pending_o,

    // Resolved interrupt cause (priority above). Execute uses this as the
    // cause for the interrupt entry.
    output wire [XLEN-1:0] int_cause_o,

    // WFI wake: some interrupt is pending AND locally enabled (mip & mie),
    // whatever mstatus.MIE / SIE and delegation say. The priv. spec resumes
    // a WFI on exactly this; the interrupt itself is only TAKEN when
    // int_pending_o is also set. Linux's idle loop executes wfi with
    // interrupts disabled and re-enables them afterwards, so gating the wake
    // on the global enable hangs it for good.
    output wire wfi_wake_o,

    // Privilege update: trap entry -> M or S; mret -> MPP; sret -> SPP.
    output wire       priv_we_o,
    output wire [1:0] priv_d_o
);

    wire            priv_m = (priv_i == PRIV_M);

    // -----------------------------------------------------------------
    // Interrupts.
    // -----------------------------------------------------------------
    wire [XLEN-1:0] pend = mip_i & mie_i;
    wire [XLEN-1:0] deleg_int = S_MODE_EN ? mideleg_i : '0;
    // M-level: not delegated. In a lower mode M interrupts are always
    // globally enabled (priv. spec).
    wire            m_en = mstatus_i[MSTATUS_MIE_BIT] | ~priv_m;
    wire [XLEN-1:0] m_take = m_en ? (pend & ~deleg_int) : '0;
    // S-level: delegated; enabled in U, and in S with SIE; never in M.
    wire            s_en = (priv_i == PRIV_U) | ((priv_i == PRIV_S) & mstatus_i[MSTATUS_SIE_BIT]);
    wire [XLEN-1:0] s_take = (S_MODE_EN && s_en) ? (pend & deleg_int) : '0;

    function automatic logic [XLEN-1:0] pick(input logic [XLEN-1:0] t);
        // MEI, MSI, MTI, SEI, SSI, STI.
        if (t[11]) return MCAUSE_MEI;
        if (t[3]) return MCAUSE_MSI;
        if (t[7]) return MCAUSE_MTI;
        if (t[9]) return MCAUSE_SEI;
        if (t[1]) return MCAUSE_SSI;
        return MCAUSE_STI;
    endfunction

    // The S_MODE_EN = 0 form is the original three-source expression, so the
    // linux-soc build is unchanged gate for gate.
    wire msi_pending = pend[3];
    wire mti_pending = pend[7];
    wire mei_pending = pend[11];

    assign int_pending_o = S_MODE_EN ? (|m_take | |s_take) :
        (mstatus_i[MSTATUS_MIE_BIT] | ~priv_m) & (mei_pending | msi_pending | mti_pending);
    assign wfi_wake_o = S_MODE_EN ? |pend : (mei_pending | msi_pending | mti_pending);
    assign int_cause_o = S_MODE_EN ? (|m_take ? pick(
        m_take
    ) : pick(
        s_take
    )) : mei_pending ? MCAUSE_MEI : msi_pending ? MCAUSE_MSI : MCAUSE_MTI;

    // -----------------------------------------------------------------
    // Delegation: a trap taken in S or U goes to S when its bit is set in
    // medeleg (exceptions) or mideleg (interrupts). Every cause code is
    // below 16.
    // -----------------------------------------------------------------
    wire entry = take_trap_i | take_interrupt_i;
    wire [3:0] code = cause_i[3:0];
    wire to_s = S_MODE_EN && !priv_m && (take_interrupt_i ? mideleg_i[code] : medeleg_i[code]);

    // -----------------------------------------------------------------
    // Redirect address.
    //   mret      -> mepc;  sret -> sepc
    //   trap/int  -> BASE = {xtvec[31:2],2'b00}; VECTORED interrupts add
    //                4*code (sync exceptions always go to BASE).
    // -----------------------------------------------------------------
    wire [XLEN-1:0] tvec = to_s ? stvec_i : mtvec_i;
    wire [XLEN-1:0] tvec_base = {tvec[31:2], 2'b00};
    wire is_vectored = (tvec[1:0] == MTVEC_VECTORED);

    // BASE + 4 * interrupt code, only for an interrupt in vectored mode.
    // csr_regfile keeps a vectored BASE 64-byte aligned (WARL), so
    // BASE[5:2] is zero and the sum is a concatenation: no carry chain on
    // the trap-entry redirect (soc-r4's worst path ended in the adder that
    // used to be here). Every interrupt code is below 16.
    wire [XLEN-1:0] vec_target = {tvec[31:6], code, 2'b00};

`ifdef VERILATOR
    always_comb
        if (take_interrupt_i && is_vectored)
            assert (vec_target == tvec_base + {26'b0, cause_i[5:0], 2'b00})
            else $fatal(1, "trap_unit: vectored target differs from BASE + 4*code");
`endif

    wire [XLEN-1:0] trap_target = (take_interrupt_i & is_vectored) ? vec_target : tvec_base;

    assign redirect_valid_o = entry | mret_i | sret_i;
    assign redirect_addr_o  = mret_i ? mepc_i : sret_i ? sepc_i : trap_target;

    // -----------------------------------------------------------------
    // CSR trap-write bundle. xepc / xcause / xtval on entry (M or S bank);
    // mstatus on entry and on both returns.
    // -----------------------------------------------------------------
    assign csr_we_mepc_o    = entry & ~to_s;
    assign csr_d_mepc_o     = pc_i;
    assign csr_we_mcause_o  = entry & ~to_s;
    assign csr_d_mcause_o   = cause_i;
    assign csr_we_mtval_o   = entry & ~to_s;
    assign csr_d_mtval_o    = tval_i;
    assign csr_we_sepc_o    = entry & to_s;
    assign csr_d_sepc_o     = pc_i;
    assign csr_we_scause_o  = entry & to_s;
    assign csr_d_scause_o   = cause_i;
    assign csr_we_stval_o   = entry & to_s;
    assign csr_d_stval_o    = tval_i;

    assign csr_we_mstatus_o = entry | mret_i | sret_i;

    logic [XLEN-1:0] mstatus_new;
    logic [     1:0] priv_new;
    wire  [     1:0] mpp = mstatus_i[MSTATUS_MPP_HI:MSTATUS_MPP_LO];

    always_comb begin
        mstatus_new = mstatus_i;
        priv_new    = priv_i;
        if (entry && to_s) begin
            mstatus_new[MSTATUS_SPIE_BIT] = mstatus_i[MSTATUS_SIE_BIT];
            mstatus_new[MSTATUS_SIE_BIT]  = 1'b0;
            mstatus_new[MSTATUS_SPP_BIT]  = priv_i[0];  // U = 0, S = 1
            priv_new                      = PRIV_S;
        end else if (entry) begin
            mstatus_new[MSTATUS_MPIE_BIT]              = mstatus_i[MSTATUS_MIE_BIT];
            mstatus_new[MSTATUS_MIE_BIT]               = 1'b0;
            mstatus_new[MSTATUS_MPP_HI:MSTATUS_MPP_LO] = priv_i;
            priv_new                                   = PRIV_M;
        end else if (mret_i) begin
            mstatus_new[MSTATUS_MIE_BIT]               = mstatus_i[MSTATUS_MPIE_BIT];
            mstatus_new[MSTATUS_MPIE_BIT]              = 1'b1;
            // MPP <- least-privileged supported mode (U).
            mstatus_new[MSTATUS_MPP_HI:MSTATUS_MPP_LO] = MSTATUS_MPP_U;
            if ((S_MODE_EN || PMP_N != 0) && mpp != PRIV_M) mstatus_new[MSTATUS_MPRV_BIT] = 1'b0;
            priv_new = S_MODE_EN ? mpp : ((mpp == PRIV_M) ? PRIV_M : PRIV_U);
        end else if (S_MODE_EN && sret_i) begin
            mstatus_new[MSTATUS_SIE_BIT]  = mstatus_i[MSTATUS_SPIE_BIT];
            mstatus_new[MSTATUS_SPIE_BIT] = 1'b1;
            mstatus_new[MSTATUS_SPP_BIT]  = 1'b0;
            mstatus_new[MSTATUS_MPRV_BIT] = 1'b0;
            priv_new                      = mstatus_i[MSTATUS_SPP_BIT] ? PRIV_S : PRIV_U;
        end
    end

    assign csr_d_mstatus_o = mstatus_new;
    assign priv_we_o       = entry | mret_i | sret_i;
    assign priv_d_o        = priv_new;

endmodule

`resetall
