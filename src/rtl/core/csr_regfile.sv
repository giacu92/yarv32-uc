`resetall
`timescale 1ns / 1ps
`default_nettype none

import rv32_pkg::*;

/**
* CSR register file — machine-mode Zicsr subset.
*
* One async read port (decode/execute drives the address via de_t.csr_addr)
* and one sync write port (posedge, whole-word write) driven by execute's
* CSR RMW result (csr_wdata / csr_wren).
*
* Implemented CSRs (machine mode): mstatus, misa, mie, mtvec, mscratch,
* mepc, mcause, mtval, mip, mcycle, minstret (11 entries, NCSR), plus the
* upper halves mcycleh / minstreth (separate flops) and the read-only Zicntr
* shadows cycle / time / instret and their h halves (2026-11-22). time is the
* CLINT's mtime, wired in on mtime_i, so software reading the CSR and the
* MMIO register sees one clock.
*
* Counter write semantics (priv. spec): a CSR write to either half of
* mcycle / minstret replaces that half, and the instruction doing the write
* does not also increment the counter -- the value written is the value the
* next instruction reads. That is what rv32mi-instret_overflow case 3 checks
* (a write to minstreth must suppress the minstret increment too).
* Unimplemented CSR addresses read as 0 and ignore writes (no
* illegal-instruction trap yet, so a read of an unimplemented CSR returns 0
* rather than trapping).
*
* Storage is FF + LUT mux, NOT a BSRAM: the implemented CSRs occupy a
* sparse, small slice of the 12-bit CSR address space (0x300..0x344), so
* they are selected by a case statement on csr_addr_i, not by direct array
* indexing. A BSRAM async read needs a contiguous index, which the sparse
* CSR map does not provide, so `(* ram_style = "block" *)` would be ignored
* anyway (and was misleading). 11 registers is cheap as flops. Unlike the
* GPR file, these CSRs ARE reset: machine-mode CSRs have architected reset
* values, and with only 11 entries a sync reset loop is trivial (no BSRAM
* single-write-port constraint, no DO->DI timing issue).
*
* Naming: ports *_i/_o; internal signals no prefix. The storage array is
* `regs` (one flop per implemented CSR); no _q/_d (array, not single flop).
*/

module csr_regfile #(
    // Supervisor mode (rv32_pkg::S_MODE_EN, plan T3). 0 = M + minimal U,
    // identical to linux-soc; 1 adds S: the S CSRs, medeleg/mideleg,
    // m/scounteren, a 2-bit privilege, the S trap-write bundle.
    parameter int S_MODE_EN = 0,
    // Sv32 (rv32_pkg::SV32_EN, plan T5): satp.MODE becomes writable.
    parameter int SV32_EN = 0,
    // PMP (rv32_pkg::PMP_N / PMP_G): pmpcfg0..3 / pmpaddr0..15, PMP_N of
    // them backed by flops; 0 = none (decode then traps every pmp CSR).
    parameter int PMP_N = rv32_pkg::PMP_N,
    parameter int PMP_G = rv32_pkg::PMP_G
) (
    input wire clk_i,
    input wire rstn_i,

    // One async read port (decode/execute drives the address).
    input  wire [    11:0] csr_addr_i,
    output wire [XLEN-1:0] csr_data_o,

    // One sync write port (driven by execute's CSR RMW result).
    input wire            csr_wren_i,
    input wire [XLEN-1:0] csr_data_i,

    // Trap-write bundle (from the trap unit, one cycle, each a distinct
    // CSR). Separate from the RMW port so a trap entry can write mepc /
    // mcause / mtval / mstatus in the same cycle a csrrw would have used
    // the single RMW port (trap suppresses the RMW, so they are mutually
    // exclusive — but the trap port wins on conflict).
    input wire            we_mepc_i,
    input wire [XLEN-1:0] d_mepc_i,
    input wire            we_mcause_i,
    input wire [XLEN-1:0] d_mcause_i,
    input wire            we_mtval_i,
    input wire [XLEN-1:0] d_mtval_i,
    input wire            we_mstatus_i,
    input wire [XLEN-1:0] d_mstatus_i,
    // S trap-write bundle (S_MODE_EN; tie 0 otherwise): a trap delegated to
    // S writes sepc / scause / stval instead of the M registers.
    input wire            we_sepc_i,
    input wire [XLEN-1:0] d_sepc_i,
    input wire            we_scause_i,
    input wire [XLEN-1:0] d_scause_i,
    input wire            we_stval_i,
    input wire [XLEN-1:0] d_stval_i,

    // Machine software interrupt pending bit, driven by the MSIP MMIO
    // slave (a write of bit[0] to MSIP_PERI_ADDR sets/clears mip.MSIP).
    // mip.MSIP is read-only from CSR writes (SW cannot clear it by
    // writing mip); the slave is the only source.
    input wire msip_i,

    // Machine timer interrupt pending bit, driven by the CLINT timer MMIO
    // slave (mtime >= mtimecmp). Like MSIP, mip.MTIP is read-only from CSR
    // writes (SW clears it by writing mtimecmp > mtime, not by writing mip);
    // the slave is the only source.
    input wire mtip_i,

    // Machine external interrupt pending bit, driven by the peripheral IRQ
    // OR-tree at the board top (currently the UART's level IRQ). Like MSIP /
    // MTIP, mip.MEIP is read-only from CSR writes; SW clears it by servicing
    // the peripheral (e.g. draining UART RX / disabling its CTRL enable),
    // not by writing mip.
    input wire meip_i,

    // Supervisor external interrupt (S_MODE_EN): the PLIC's context 1.
    // Read as mip.SEIP. The software-writable SEIP bit of the spec is NOT
    // implemented (SEIP reads the line only): a csrrs/csrrc on mip would
    // otherwise copy a momentarily high line into the software bit and leave
    // an S external interrupt pending forever. Neither OpenSBI nor Linux
    // writes SEIP.
    input wire seip_i,

    // Combinational CSR taps for the trap unit (mtvec / mepc redirect,
    // mstatus MIE/MPIE, mip / mie for interrupt pending). Separate
    // outputs so the trap path does not steal the async RMW read.
    output wire [XLEN-1:0] mtvec_o,
    output wire [XLEN-1:0] mepc_o,
    output wire [XLEN-1:0] mstatus_o,
    output wire [XLEN-1:0] mip_o,
    output wire [XLEN-1:0] mie_o,
    // S taps (S_MODE_EN; constant 0 otherwise).
    output wire [XLEN-1:0] stvec_o,
    output wire [XLEN-1:0] sepc_o,
    output wire [XLEN-1:0] medeleg_o,
    output wire [XLEN-1:0] mideleg_o,
    output wire [     2:0] mcounteren_o,
    output wire [     2:0] scounteren_o,

    // The CLINT's 64-bit mtime, for the read-only time / timeh CSRs.
    input wire [63:0] mtime_i,

    // Instruction retire stat (consumed by minstret). Future
    // mhpmcounter / branch-prediction counters would add their own
    // retire-side inputs here when implemented.
    input wire instr_retire_i,  // instruction retired (commit)

    // Current privilege, PRIV_U / PRIV_S / PRIV_M (S only with S_MODE_EN).
    // Written by the trap unit on trap entry and on mret / sret. Resets to M.
    input  wire       priv_we_i,
    input  wire [1:0] priv_d_i,
    output wire [1:0] priv_o,
    // satp, for the MMU (SV32_EN).
    output wire [XLEN-1:0] satp_o,
    // PMP entries for the checkers (pmp_check.sv): the cfg bytes and the RAW
    // pmpaddr values (each checker applies the granularity itself).
    output wire [ ((PMP_N>0)?PMP_N:1)*8-1:0] pmpcfg_o,
    output wire [((PMP_N>0)?PMP_N:1)*32-1:0] pmpaddr_o
);
    // Index map: implemented CSRs packed into a 9-entry array. The case
    // statements below translate the 12-bit CSR address to/from this index.
    localparam int unsigned NCSR = 11;
    logic [XLEN-1:0] regs                                                             [NCSR-1:0];
    logic [XLEN-1:0] csr_rdata;

    // Upper halves of the 64-bit counters; the low halves stay regs[9]
    // (mcycle) and regs[10] (minstret).
    logic [XLEN-1:0] mcycleh_q;
    logic [XLEN-1:0] minstreth_q;

    wire             wr_mcycle = csr_wren_i && (csr_addr_i == CSR_ADDR_MCYCLE);
    wire             wr_mcycleh = csr_wren_i && (csr_addr_i == CSR_ADDR_MCYCLEH);
    wire             wr_minstret = csr_wren_i && (csr_addr_i == CSR_ADDR_MINSTRET);
    wire             wr_minstreth = csr_wren_i && (csr_addr_i == CSR_ADDR_MINSTRETH);
    wire  [    63:0] mcycle_inc = {mcycleh_q, regs[9]} + 64'd1;
    // instr_retire_i is execute's COMMIT-cycle pulse (op_commits), the same
    // cycle a CSR instruction's write lands -- so a minstret/minstreth write
    // suppresses exactly its own instruction's increment. (It used to be the
    // registered ex_valid, a cycle late: a csrr right after an instruction
    // then read a count that did not yet include it.)
    wire  [    63:0] minstret_inc = {minstreth_q, regs[10]} + {63'd0, instr_retire_i};

    // Architected reset values (M-mode). misa = RV32 I/M/A/C:
    //   MXL[31:30]=1 (RV32), A=bit0, C=bit2, I=bit8, M=bit13.
    // linux-soc, 2026-11-22: A is implemented (LR/SC + AMOs, execute_stage),
    // so bit 0 is set again. The history below is `main`'s.
    // A (bit 0) is deliberately CLEAR: this core decodes every standard AMO /
    // LR / SC as illegal (decode_stage.sv, OPC_AMO carries only Zilx), so
    // advertising A would invite software that trusts misa -- a Linux kernel
    // or OpenSBI -- to execute instructions that trap. Until 2026-11-22 this
    // read 0x4000_2105, i.e. it claimed A. Set bit 0 again only together with
    // a real A implementation. Guarded by sw/isa/csr_ops.
    // mstatus resets with MPP = 2'b11 (M): only M-mode is implemented, so
    // MPP is effectively read-only 11 (see MSTATUS_RESET in rv32_pkg).
    // linux-soc, 2026-11-27: U-mode is implemented (bit 20). A nommu M-mode
    // Linux kernel runs userspace in U (start_thread clears MPP) and only
    // handles ecall cause 8, so M-only cannot run a single syscall.
    // S_MODE_EN adds S (bit 18).
    // linux-mmu, 2026-12-04: M is bit 12. Every value above (0x...2105,
    // 0x...2104) set bit 13, which is N (user-level interrupts), and left
    // M clear -- OpenSBI's banner printed "Base ISA: rv32iacn". Spelled out
    // by letter now so it cannot drift again.
    localparam logic [XLEN-1:0] MISA_RESET = (32'd1 << 30)  // MXL = 1: RV32
    | (32'(S_MODE_EN) << 18)  // S
    | (32'd1 << 20)  // U
    | (32'd1 << 12)  // M
    | (32'd1 << 8)  // I
    | (32'd1 << 2)  // C
    | (32'd1 << 0);  // A
    logic [1:0] priv_q;

    // Supervisor state (S_MODE_EN). sstatus / sie / sip are views of the M
    // registers, not storage.
    logic [XLEN-1:0] medeleg_q, mideleg_q, stvec_q, sscratch_q, sepc_q, scause_q, stval_q;
    logic [XLEN-1:0] satp_q;
    logic [2:0] mcounteren_q, scounteren_q;
    // -----------------------------------------------------------------
    // PMP CSRs (PMP_N > 0). pmpcfg k (0x3A0 + k) holds entries 4k..4k+3 on
    // RV32; pmpaddr i is 0x3B0 + i. Entries >= PMP_N, and every other
    // address in 0x3A0-0x3EF, read 0 and ignore writes (decode lets them
    // through only with PMP_N > 0). WARL, following Spike:
    //   - cfg bits 6:5 read 0; R = 0 with W = 1 stores W = 0;
    //   - with G >= 1, A = NA4 is not selectable and stores NAPOT;
    //   - a locked entry (L) ignores writes to its cfg and its pmpaddr, and
    //     a locked TOR entry i also locks pmpaddr i-1 (its lower bound);
    //   - pmpaddr reads back with bits [G-1:0] = 0 in OFF / TOR and bits
    //     [G-2:0] = 1 in NAPOT; the stored value keeps every bit, so a mode
    //     change shows the written bits again (rv32mi-pmpaddr).
    // Reset: every entry OFF and unlocked (spec), pmpaddr 0.
    // -----------------------------------------------------------------
    localparam int PNW = (PMP_N > 0) ? PMP_N : 1;
    logic [ 7:0] pmpcfg_q [PNW];
    logic [31:0] pmpaddr_q[PNW];

    function automatic logic [7:0] pmpcfg_legal(input logic [7:0] b);
        logic [7:0] c;
        c = b & 8'h9F;
        if (!c[0]) c[1] = 1'b0;
        if (PMP_G >= 1 && c[4:3] == 2'b10) c[4:3] = 2'b11;
        return c;
    endfunction

    // Per entry, as wires (no function reads the arrays: yosys / sv2v and
    // some vendor front ends do not take a module array inside a function):
    //   pmpaddr_rv  the read view (granularity applied by mode);
    //   pmpaddr_wok writable: entry not locked, and entry i+1 not a locked
    //               TOR entry (whose lower bound this pmpaddr is).
    logic [31:0] pmpaddr_rv[PNW];
    logic [PNW-1:0] pmpaddr_wok;
    always_comb begin
        for (int i = 0; i < PNW; i++) begin
            pmpaddr_rv[i] = pmpcfg_q[i][4] ?
                (pmpaddr_q[i] | ((PMP_G >= 2) ? ((32'd1 << (PMP_G - 1)) - 32'd1) : 32'd0)) :
                (pmpaddr_q[i] & ~((32'd1 << PMP_G) - 32'd1));
            pmpaddr_wok[i] = !pmpcfg_q[i][7];
            if (i + 1 < PNW)
                if (pmpcfg_q[(i+1<PNW)?i+1 : i][7] && pmpcfg_q[(i+1<PNW)?i+1 : i][4:3] == 2'b01)
                    pmpaddr_wok[i] = 1'b0;
        end
    end

    wire pmpcfg_sel = (PMP_N != 0) && (csr_addr_i[11:4] == 8'h3A) && (csr_addr_i[3:2] == 2'b00);
    wire pmpaddr_sel = (PMP_N != 0) && (csr_addr_i[11:4] == 8'h3B);
    logic [XLEN-1:0] pmp_rdata;
    always_comb begin
        pmp_rdata = '0;
        for (int i = 0; i < PMP_N; i++) begin
            if (pmpcfg_sel && csr_addr_i[1:0] == 2'(i / 4)) pmp_rdata[8*(i%4)+:8] = pmpcfg_q[i];
            if (pmpaddr_sel && csr_addr_i[3:0] == 4'(i)) pmp_rdata = pmpaddr_rv[i];
        end
    end

    always_ff @(posedge clk_i) begin
        if (!rstn_i) begin
            for (int i = 0; i < PNW; i++) begin
                pmpcfg_q[i]  <= '0;
                pmpaddr_q[i] <= '0;
            end
        end else if (csr_wren_i) begin
            for (int i = 0; i < PMP_N; i++) begin
                if (pmpcfg_sel && csr_addr_i[1:0] == 2'(i / 4) && !pmpcfg_q[i][7])
                    pmpcfg_q[i] <= pmpcfg_legal(csr_data_i[8*(i%4)+:8]);
                if (pmpaddr_sel && csr_addr_i[3:0] == 4'(i) && pmpaddr_wok[i])
                    pmpaddr_q[i] <= csr_data_i;
            end
        end
    end

    for (genvar i = 0; i < PNW; i++) begin : g_pmp_out
        assign pmpcfg_o[8*i+:8]    = (PMP_N != 0) ? pmpcfg_q[i] : 8'd0;
        assign pmpaddr_o[32*i+:32] = (PMP_N != 0) ? pmpaddr_q[i] : 32'd0;
    end

    // mip as software reads it: the stored bits plus the S external line.
    wire [XLEN-1:0] mip_rd = S_MODE_EN ? (regs[8] | {22'b0, seip_i, 9'b0}) : regs[8];

    always_comb begin
        case (csr_addr_i)
            CSR_ADDR_MSTATUS:    csr_rdata = regs[0];
            CSR_ADDR_MISA:       csr_rdata = regs[1];
            CSR_ADDR_MIE:        csr_rdata = regs[2];
            CSR_ADDR_MTVEC:      csr_rdata = regs[3];
            CSR_ADDR_MSCRATCH:   csr_rdata = regs[4];
            CSR_ADDR_MEPC:       csr_rdata = regs[5];
            CSR_ADDR_MCAUSE:     csr_rdata = regs[6];
            CSR_ADDR_MTVAL:      csr_rdata = regs[7];
            CSR_ADDR_MIP:        csr_rdata = mip_rd;
            CSR_ADDR_MCYCLE:     csr_rdata = regs[9];
            CSR_ADDR_MINSTRET:   csr_rdata = regs[10];
            CSR_ADDR_MCYCLEH:    csr_rdata = mcycleh_q;
            CSR_ADDR_MINSTRETH:  csr_rdata = minstreth_q;
            CSR_ADDR_CYCLE:      csr_rdata = regs[9];
            CSR_ADDR_TIME:       csr_rdata = mtime_i[31:0];
            CSR_ADDR_INSTRET:    csr_rdata = regs[10];
            CSR_ADDR_CYCLEH:     csr_rdata = mcycleh_q;
            CSR_ADDR_TIMEH:      csr_rdata = mtime_i[63:32];
            CSR_ADDR_INSTRETH:   csr_rdata = minstreth_q;
            // Supervisor (decode makes them illegal when S_MODE_EN = 0).
            CSR_ADDR_MEDELEG:    csr_rdata = medeleg_q;
            CSR_ADDR_MIDELEG:    csr_rdata = mideleg_q;
            CSR_ADDR_MCOUNTEREN: csr_rdata = {29'b0, mcounteren_q};
            CSR_ADDR_SSTATUS:    csr_rdata = regs[0] & SSTATUS_MASK;
            CSR_ADDR_SIE:        csr_rdata = regs[2] & mideleg_q;
            CSR_ADDR_STVEC:      csr_rdata = stvec_q;
            CSR_ADDR_SCOUNTEREN: csr_rdata = {29'b0, scounteren_q};
            CSR_ADDR_SSCRATCH:   csr_rdata = sscratch_q;
            CSR_ADDR_SEPC:       csr_rdata = sepc_q;
            CSR_ADDR_SCAUSE:     csr_rdata = scause_q;
            CSR_ADDR_STVAL:      csr_rdata = stval_q;
            CSR_ADDR_SIP:        csr_rdata = mip_rd & mideleg_q;
            CSR_ADDR_SATP:       csr_rdata = satp_q;
            // pmp CSRs (0 with PMP_N = 0), else unimplemented: read as 0.
            default:             csr_rdata = pmp_rdata;
        endcase
    end

    always_ff @(posedge clk_i) begin
        if (!rstn_i) begin
            priv_q       <= PRIV_M;
            medeleg_q    <= '0;
            mideleg_q    <= '0;
            stvec_q      <= '0;
            sscratch_q   <= '0;
            sepc_q       <= '0;
            scause_q     <= '0;
            stval_q      <= '0;
            satp_q       <= '0;
            mcounteren_q <= '0;
            scounteren_q <= '0;
            mcycleh_q    <= '0;
            minstreth_q  <= '0;
            for (int i = 0; i < NCSR; i++) begin

                if (i == 0) begin
                    regs[i] <= MSTATUS_RESET;  // MPP = 2'b11 (M), MIE = MPIE = 0
                end else if (i == 1) begin
                    regs[i] <= MISA_RESET;  // misa is read-only WARL, so reset to RV32IMAC
                end else begin
                    regs[i] <= '0;
                end
            end
        end else begin

            // 64-bit counters. mcycle counts every cycle, minstret every
            // retire. A CSR write to EITHER half suppresses the whole
            // counter's increment that cycle -- the written value is what
            // the next instruction reads, and the untouched half holds
            // (no carry from an increment that did not happen).
            if (!(wr_mcycle || wr_mcycleh)) begin
                regs[9]   <= mcycle_inc[31:0];
                mcycleh_q <= mcycle_inc[63:32];
            end
            if (!(wr_minstret || wr_minstreth)) begin
                regs[10]    <= minstret_inc[31:0];
                minstreth_q <= minstret_inc[63:32];
            end

            if (priv_we_i) priv_q <= priv_d_i;

            // --- Trap-write bundle (one cycle, each a distinct CSR).
            // Priority over the RMW port: a trap suppresses the RMW this
            // cycle, so they never collide, but the trap port wins anyway. ---
            if (we_mstatus_i) regs[0] <= d_mstatus_i;
            if (we_mepc_i) regs[5] <= d_mepc_i;
            if (we_mcause_i) regs[6] <= d_mcause_i;
            if (we_mtval_i) regs[7] <= d_mtval_i;

            // --- mstatus RMW (only if no trap write). M and U exist, so
            // MPP is WARL {00, 11}: 00 stays U, anything else (including the
            // unsupported S encoding 01) reads back M. Other bits raw (only
            // M-mode can write mstatus). ---
            if (!we_mstatus_i && csr_wren_i && (csr_addr_i == CSR_ADDR_MSTATUS)) begin
                if (S_MODE_EN) begin
                    // Only the M/S/U fields are writable; MPP is WARL
                    // {U, S, M}, the reserved 2'b10 reads back M.
                    regs[0] <= (regs[0] & ~MSTATUS_WMASK_MSU) | (csr_data_i & MSTATUS_WMASK_MSU);
                    if (csr_data_i[12:11] == 2'b10)
                        regs[0][MSTATUS_MPP_HI:MSTATUS_MPP_LO] <= MSTATUS_MPP_M;
                end else begin
                    regs[0] <= {
                        csr_data_i[31:13],
                        (csr_data_i[12:11] == MSTATUS_MPP_U) ? MSTATUS_MPP_U : MSTATUS_MPP_M,
                        csr_data_i[10:0]
                    };
                end
            end
            // sstatus: the S view of mstatus.
            if (S_MODE_EN && !we_mstatus_i && csr_wren_i && (csr_addr_i == CSR_ADDR_SSTATUS))
                regs[0] <= (regs[0] & ~SSTATUS_MASK) | (csr_data_i & SSTATUS_MASK);

            // --- mtvec RMW: MODE masked to direct / vectored only
            // ({1'b0, bit[0]} — bit[1] cleared, other modes collapse to
            // direct). BASE in [31:2] raw in direct mode; in VECTORED mode
            // BASE is WARL 64-byte aligned (BASE[5:2] forced to 0, a
            // constraint the privileged spec allows). That makes the
            // vectored target BASE | 4*code a wire concatenation in
            // trap_unit instead of a 32-bit adder: the adder's carry chain
            // was the end of soc-r4's worst path (mip -> interrupt cause ->
            // vec_target -> fetch pc_q), and every cause code fits in 4 bits.
            if (csr_wren_i && (csr_addr_i == CSR_ADDR_MTVEC))
                regs[3] <= {
                    csr_data_i[31:6], csr_data_i[0] ? 4'b0000 : csr_data_i[5:2], 1'b0, csr_data_i[0]
                };

            // --- mie RMW: raw. MSIE / MTIE / MEIE are all backed by a real
            // pending source (msip_peri / clint_timer / the peri IRQ tree). ---
            if (csr_wren_i && (csr_addr_i == CSR_ADDR_MIE))
                regs[2] <= S_MODE_EN ? (csr_data_i & 32'h0000_0AAA) : csr_data_i;
            // sie: the delegated bits of mie.
            if (S_MODE_EN && csr_wren_i && (csr_addr_i == CSR_ADDR_SIE))
                regs[2] <= (regs[2] & ~mideleg_q) | (csr_data_i & mideleg_q);

            // --- mscratch RMW: raw. ---
            if (csr_wren_i && (csr_addr_i == CSR_ADDR_MSCRATCH)) regs[4] <= csr_data_i;

            // --- mepc / mcause / mtval RMW: raw (trap write above wins). ---
            if (!we_mepc_i && csr_wren_i && (csr_addr_i == CSR_ADDR_MEPC))
                regs[5] <= S_MODE_EN ? {csr_data_i[31:1], 1'b0} : csr_data_i;
            if (!we_mcause_i && csr_wren_i && (csr_addr_i == CSR_ADDR_MCAUSE))
                regs[6] <= csr_data_i;
            if (!we_mtval_i && csr_wren_i && (csr_addr_i == CSR_ADDR_MTVAL)) regs[7] <= csr_data_i;

            // --- mip: MSIP (bit3), MTIP (bit7) and MEIP (bit11) track
            // msip_i / mtip_i / meip_i every cycle (read-only from CSR write —
            // SW clears them at the source: the MSIP MMIO register, mtimecmp,
            // or the peripheral raising the external IRQ). The other bits are
            // RMW-writable. ---
            regs[8][3]  <= msip_i;
            regs[8][7]  <= mtip_i;
            regs[8][11] <= meip_i;
            if (S_MODE_EN) begin
                // SSIP and STIP are software-writable from M; SSIP also
                // from S through sip when delegated. SEIP is the line only
                // (see seip_i). Every other bit reads 0.
                if (csr_wren_i && (csr_addr_i == CSR_ADDR_MIP)) begin
                    regs[8][1] <= csr_data_i[1];
                    regs[8][5] <= csr_data_i[5];
                end
                if (csr_wren_i && (csr_addr_i == CSR_ADDR_SIP) && mideleg_q[1])
                    regs[8][1] <= csr_data_i[1];
            end else if (csr_wren_i && (csr_addr_i == CSR_ADDR_MIP)) begin
                regs[8][2:0]   <= csr_data_i[2:0];
                regs[8][6:4]   <= csr_data_i[6:4];
                regs[8][10:8]  <= csr_data_i[10:8];
                regs[8][31:12] <= csr_data_i[31:12];
            end

            // --- Supervisor registers (S_MODE_EN). The S trap-write
            // bundle wins over a CSR write, as for the M registers. ---
            if (S_MODE_EN) begin
                if (we_sepc_i) sepc_q <= d_sepc_i;
                else if (csr_wren_i && (csr_addr_i == CSR_ADDR_SEPC))
                    sepc_q <= {csr_data_i[31:1], 1'b0};
                if (we_scause_i) scause_q <= d_scause_i;
                else if (csr_wren_i && (csr_addr_i == CSR_ADDR_SCAUSE)) scause_q <= csr_data_i;
                if (we_stval_i) stval_q <= d_stval_i;
                else if (csr_wren_i && (csr_addr_i == CSR_ADDR_STVAL)) stval_q <= csr_data_i;
                if (csr_wren_i && (csr_addr_i == CSR_ADDR_MEDELEG))
                    medeleg_q <= csr_data_i & MEDELEG_MASK;
                if (csr_wren_i && (csr_addr_i == CSR_ADDR_MIDELEG))
                    mideleg_q <= csr_data_i & MIDELEG_MASK;
                if (csr_wren_i && (csr_addr_i == CSR_ADDR_MCOUNTEREN))
                    mcounteren_q <= csr_data_i[2:0];
                if (csr_wren_i && (csr_addr_i == CSR_ADDR_SCOUNTEREN))
                    scounteren_q <= csr_data_i[2:0];
                if (csr_wren_i && (csr_addr_i == CSR_ADDR_SSCRATCH)) sscratch_q <= csr_data_i;
                // stvec: same WARL as mtvec (vectored BASE 64-byte aligned).
                if (csr_wren_i && (csr_addr_i == CSR_ADDR_STVEC))
                    stvec_q <= {
                        csr_data_i[31:6],
                        csr_data_i[0] ? 4'b0000 : csr_data_i[5:2],
                        1'b0,
                        csr_data_i[0]
                    };
                // satp: Bare only until the MMU exists (MODE is WARL; a
                // write selecting Sv32 is ignored as a whole, as the spec
                // requires for an unsupported mode). Linux probes this.
                // ASID (bits 30:22) is not implemented and reads 0 (D63):
                // Linux writes all-ones and enables its ASID allocator if
                // any bit sticks, after which it stops flushing on context
                // switch -- wrong for a TLB that does not tag by ASID.
                // With SV32_EN, MODE = Sv32 is accepted (ASID still not stored).
                if (csr_wren_i && (csr_addr_i == CSR_ADDR_SATP) && (SV32_EN != 0 || !csr_data_i[31]))
                    satp_q <= {(SV32_EN != 0) && csr_data_i[31], 9'b0, csr_data_i[21:0]};
            end

            // --- mcycle / minstret RMW (overrides the increment above). ---
            if (wr_mcycle) regs[9] <= csr_data_i;
            if (wr_mcycleh) mcycleh_q <= csr_data_i;
            if (wr_minstret) regs[10] <= csr_data_i;
            if (wr_minstreth) minstreth_q <= csr_data_i;
            // cycle / time / instret and their h halves are read-only
            // shadows: a write to them is ignored here (and is an illegal
            // instruction once the illegal-CSR trap exists).
            // misa is read-only here: ignore writes.
        end
    end

    // Registered read (experiment): the decode-side address is presented one
    // cycle and the data comes out the next, so the read mux is no longer in
    // the same cycle as everything it feeds. Execute holds the CSR op an
    // extra cycle to collect it.
    logic [XLEN-1:0] csr_rdata_q;

    always_ff @(posedge clk_i) begin
        if (!rstn_i) csr_rdata_q <= '0;
        else csr_rdata_q <= csr_rdata;
    end

    assign csr_data_o   = csr_rdata_q;

    // Trap-unit taps (combinational). mip_o reflects the live msip_i /
    // mtip_i / meip_i bits via regs[8] (updated every cycle above).
    assign mtvec_o      = regs[3];
    assign mepc_o       = regs[5];
    assign mstatus_o    = regs[0];
    assign mip_o        = mip_rd;
    assign mie_o        = regs[2];
    assign priv_o       = priv_q;
    assign satp_o       = satp_q;
    assign stvec_o      = S_MODE_EN ? stvec_q : '0;
    assign sepc_o       = S_MODE_EN ? sepc_q : '0;
    assign medeleg_o    = S_MODE_EN ? medeleg_q : '0;
    assign mideleg_o    = S_MODE_EN ? mideleg_q : '0;
    assign mcounteren_o = S_MODE_EN ? mcounteren_q : '0;
    assign scounteren_o = S_MODE_EN ? scounteren_q : '0;

`ifdef VERILATOR
    // Sim-only: mirror the reset values at time 0 so waveforms/logs do not
    // show X before the first reset edge. Matches the sync reset above.
    initial begin
        regs[0]     = MSTATUS_RESET;
        regs[1]     = MISA_RESET;
        regs[2]     = '0;
        regs[3]     = '0;
        regs[4]     = '0;
        regs[5]     = '0;
        regs[6]     = '0;
        regs[7]     = '0;
        regs[8]     = '0;
        regs[9]     = '0;
        regs[10]    = '0;
        mcycleh_q   = '0;
        minstreth_q = '0;
        priv_q      = PRIV_M;
    end
`endif

endmodule

`resetall
