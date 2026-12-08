/*
 * mmu.sv -- Sv32 translation at the CPU's memory ports (plan §6.5 T5, D64..).
 *
 * Instantiated by the CPU top only when SV32_EN = 1. With translation off
 * (M-mode, MPRV off, or satp.MODE = Bare) every port is a wire, gated only
 * by "the MMU has nothing of its own in flight", so the M-mode fast paths
 * (live D-mem load launch, in-cycle fetch launch) are unchanged.
 *
 * With translation on:
 *
 *   D side. Execute drives every access through its captured launch
 *   (d_xlate_o turns its live load launch and its peri split off), so the
 *   request presented here comes from flops (mem_addr_q & co). Cycle L: the
 *   DTLB is looked up on it and the result -- PA or fault -- is registered
 *   (dres_*). Cycle L+1: a fault is returned in place of wready
 *   (c_dfault_o); a good translation is accepted (wready, from flops) into
 *   the one-entry output buffer, which then drives the D-mem or the peri
 *   bridge, by PA bit PERI_ADDR_BIT, from flops. Permission is therefore
 *   known before a posted store retires: store page faults are precise.
 *   A DTLB miss starts the walker and re-looks-up after the fill.
 *
 *   I side. Fetch's request is registered into a one-entry stage (ready
 *   = stage empty), so fetch's in-cycle launch path ends at a flop. The
 *   ITLB is looked up on the stage and the PA goes to the I-cache; a fault
 *   is returned as a response with c_ifault_o, in order, once every older
 *   I-cache response has been delivered (fetch's own inflight count says
 *   only this stage's request is outstanding).
 *
 *   Walker. Two levels, through the D-mem port (coherent with stores
 *   through the D-cache). The D side has priority over the I side, and the
 *   output buffer (an older access) over both. Svade: A = 0, or D = 0 on a
 *   store, page-faults; the hardware never writes a PTE. A leaf whose PPN
 *   reaches above 4 GiB, and a PTE address in the peripheral window, are
 *   access faults. The TLBs never hold an entry with A = 0; a store that
 *   hits an entry with D = 0 re-walks (so a PTE whose D was set by software
 *   since the fill is picked up without an sfence).
 *
 *   TLBs: fully associative, round-robin replacement, 4 KiB pages and 4 MiB
 *   megapages, no ASID (satp.ASID reads 0, D63), global flush on flush_i
 *   (sfence.vma, satp write). A walk in progress at a flush does not fill.
 *
 *   Every request this block takes is completed with exactly one response
 *   (data or fault), even if the core has meanwhile redirected: fetch counts
 *   its killed requests' responses (stale_q) and drops them.
 */
`resetall
`default_nettype none
`timescale 1ns / 1ps

import rv32_pkg::*;

module mmu #(
    // I-side physical range: a translated fetch outside it is an access
    // fault (fetch's own check is on the virtual pc and is off here).
    parameter int IMEM_ADDR_W = 32,
    parameter int ITLB_N = 4,
    parameter int DTLB_N = 4
) (
    input wire clk_i,
    input wire rstn_i,

    // Translation control (CSR flops).
    input wire [     1:0] priv_i,
    input wire [XLEN-1:0] mstatus_i,
    input wire [XLEN-1:0] satp_i,
    input wire            flush_i,     // sfence.vma retire / satp write

    // Core D side (execute's D-mem port) and its sideband.
    input  mem_req_t c_dreq_i,
    output mem_rsp_t c_drsp_o,
    // The same request built from execute's flops only (its captured launch,
    // which is all it drives while d_xlate_o is set). Every translated-mode
    // decision reads this one: c_dreq_i also carries the live load launch's
    // ALU address behind a mux whose select is only DYNAMICALLY off under
    // translation, and timing analysis sees the static path (soc-r8v:
    // -4.04 ns, EA adder -> DTLB compare -> walker start).
    input  mem_req_t c_dcap_i,
    input  wire      c_amo_i,          // AMO: store-type permission on its read
    input  wire      c_atomic_i,       // LR/SC/AMO: access fault on a peri PA
    output wire      c_dfault_o,       // in place of wready: the access faults
    output wire      c_dfault_pf_o,    // 1 = page fault, 0 = access fault
    output wire      d_xlate_o,        // D translation on (to execute)
    // Core peri side (execute's peri port; used only with D translation off).
    input  mem_req_t c_preq_i,
    output mem_rsp_t c_prsp_o,
    // Downstream D-mem and peri bridge.
    output mem_req_t m_dreq_o,
    input  mem_rsp_t m_drsp_i,
    output mem_req_t m_preq_o,
    input  mem_rsp_t m_prsp_i,

    // Core I side (fetch) and downstream I-mem.
    input  ifetch_req_t c_ireq_i,
    output ifetch_rsp_t c_irsp_o,
    // c_irsp_o.ready split by region (rv32_pkg::IFETCH_NC_BIT), flop-only:
    // pass-through forwards the I-mem's split readies, translate mode
    // answers its own address-independent ready on both.
    output wire         c_irdy_c_o,
    output wire         c_irdy_nc_o,
    output wire         c_ifault_o,    // with rvalid: the fetch faulted
    output wire         c_ifault_pf_o, // 1 = page fault, 0 = access fault
    output wire         i_xlate_o,     // fetch translation on (to fetch)
    // Fetch's outstanding-read count (a flop): requests the I port accepted,
    // this stage's included, minus responses delivered (faults included).
    input  wire [1:0]   fe_inflight_i,
    output ifetch_req_t m_ireq_o,
    input  ifetch_rsp_t m_irsp_i,
    input  wire         m_irdy_c_i,
    input  wire         m_irdy_nc_i,

    // PMP on the physical addresses of translated accesses (pmp_check at
    // the CPU top; tie the denies 0 without PMP). A deny is an ACCESS fault
    // of the access's own type, below a page fault in priority:
    //   I  : the stage's PA (i_pa), checked as a fetch at priv_i -- one
    //        check per 8-byte block, as in fetch (granules >= 8 bytes).
    //   D  : the DTLB lookup's PA (d_pa) with the effective privilege,
    //        registered into dres_fault_q with the permission check.
    //   PTW: the walker's PTE address (w_addr_q, a flop), checked as an S
    //        read (spec: implicit page-table accesses are S accesses); a
    //        denied PTE read is never issued and ends the walk with an
    //        access fault.
    output wire [XLEN-1:0] pmp_i_pa_o,
    input  wire            pmp_i_deny_i,
    output wire [XLEN-1:0] pmp_d_pa_o,
    output wire            pmp_d_r_o,
    output wire            pmp_d_w_o,
    input  wire            pmp_d_deny_i,
    output wire [XLEN-1:0] pmp_w_pa_o,
    input  wire            pmp_w_deny_i
);

    // =================================================================
    // Mode
    // =================================================================
    wire       satp_on = satp_i[31];
    wire       mprv = mstatus_i[MSTATUS_MPRV_BIT];
    wire       sum = mstatus_i[MSTATUS_SUM_BIT];
    wire       mxr = mstatus_i[MSTATUS_MXR_BIT];
    wire [1:0] mpp = mstatus_i[12:11];
    wire [1:0] dpriv = ((priv_i == PRIV_M) && mprv) ? mpp : priv_i;
    wire       d_xlate = satp_on && (dpriv != PRIV_M);
    wire       i_xlate = satp_on && (priv_i != PRIV_M);
    assign d_xlate_o = d_xlate;
    assign i_xlate_o = i_xlate;

    // =================================================================
    // TLB entries
    // =================================================================
    typedef struct packed {
        logic        v;
        logic [19:0] vpn;
        logic        mega;
        logic [19:0] ppn;
        logic        r;
        logic        w;
        logic        x;
        logic        u;
        logic        d;
    } tlbe_t;

    function automatic logic tlb_match(input tlbe_t e, input logic [19:0] vpn);
        return e.v && (e.vpn[19:10] == vpn[19:10]) && (e.mega || (e.vpn[9:0] == vpn[9:0]));
    endfunction

    function automatic logic [XLEN-1:0] tlb_pa(input tlbe_t e, input logic [XLEN-1:0] va);
        return e.mega ? {e.ppn[19:10], va[21:0]} : {e.ppn, va[11:0]};
    endfunction

    // Privilege part of the permission check. S may load/store a U page
    // only with SUM, and never executes one; U never touches an S page.
    function automatic logic perm_ok(input tlbe_t e, input logic fetch, input logic st,
                                     input logic [1:0] p);
        logic pr;
        if (e.u) pr = (p == PRIV_U) || (!fetch && sum);
        else pr = (p != PRIV_U);
        if (fetch) return pr && e.x;
        if (st) return pr && e.w;
        return pr && (e.r || (mxr && e.x));
    endfunction

    tlbe_t itlb_q[ITLB_N];
    tlbe_t dtlb_q[DTLB_N];
    logic [$clog2(ITLB_N)-1:0] irr_q;
    logic [$clog2(DTLB_N)-1:0] drr_q;

    // =================================================================
    // Walker state (declared early: both sides read it)
    // =================================================================
    typedef enum logic [1:0] {
        W_IDLE,
        W_REQ,
        W_WAIT
    } wst_t;
    wst_t            w_state_q;
    logic            w_for_i_q;  // walk serves the I side
    logic            w_st_q;  // store-type access (D-bit check)
    logic            w_l1_q;  // reading the level-1 PTE
    logic            w_nofill_q;  // a flush arrived during this walk
    logic [XLEN-1:0] w_va_q;
    logic [XLEN-1:0] w_addr_q;  // PTE physical address
    // Result, one cycle after the PTE arrived (or after an immediate fault).
    logic            w_done_q;
    logic            w_done_i_q;  // result belongs to the I side
    logic            w_fault_q;
    logic            w_pf_q;

    // =================================================================
    // D side
    // =================================================================
    // Translation result for the held core request.
    logic            dres_v_q;
    logic            dres_fault_q;
    logic            dres_pf_q;
    logic [XLEN-1:0] dres_pa_q;
    logic            d_walking_q;  // the walker is serving the held D request

    // Output buffer: one translated access, driven from flops.
    logic            ob_v_q;
    logic            ob_we_q;
    logic            ob_peri_q;
    logic [XLEN-1:0] ob_addr_q;
    logic [XLEN-1:0] ob_wdata_q;
    logic [STRB_WIDTH-1:0] ob_wstrb_q;
    // A translated read is outstanding (core-owned), and on which port.
    logic            rd_pend_q;
    logic            rd_peri_q;

    wire c_dv = c_dcap_i.wvalid;
    wire d_st = c_dcap_i.we | c_amo_i;
    wire [19:0] d_vpn = c_dcap_i.addr[31:12];

    logic  dhit;
    tlbe_t dent;
    always_comb begin
        dhit = 1'b0;
        dent = '0;
        for (int k = 0; k < DTLB_N; k++)
            if (!dhit && tlb_match(dtlb_q[k], d_vpn)) begin
                dhit = 1'b1;
                dent = dtlb_q[k];
            end
    end
    wire [XLEN-1:0] d_pa = tlb_pa(dent, c_dcap_i.addr);
    // A store-type access to an entry with D = 0 re-walks rather than
    // faulting off a possibly stale entry.
    wire d_usable = dhit && (!d_st || dent.d);
    wire d_lookup = d_xlate && c_dv && !dres_v_q && !d_walking_q;
    wire d_walk_req = d_lookup && !d_usable;
    wire d_perm = perm_ok(dent, 1'b0, d_st, dpriv);
    wire d_af = c_atomic_i && d_pa[PERI_ADDR_BIT];
    assign pmp_d_pa_o = d_pa;
    assign pmp_d_r_o  = !c_dcap_i.we || c_amo_i;
    assign pmp_d_w_o  = d_st;

    // The D port belongs to the MMU (buffer, outstanding read, walker) or
    // to the core's untranslated pass-through.
    wire d_busy = ob_v_q || rd_pend_q || (w_state_q != W_IDLE) || dres_v_q;
    wire d_pass = !d_xlate && !d_busy;

    wire d_accept = d_xlate && c_dv && dres_v_q && !dres_fault_q && !ob_v_q;
    assign c_dfault_o    = d_xlate && c_dv && dres_v_q && dres_fault_q;
    assign c_dfault_pf_o = dres_pf_q;

    wire w_port = (w_state_q == W_REQ) && !ob_v_q && !rd_pend_q && !pmp_w_deny_i;
    assign pmp_w_pa_o = w_addr_q;

    always_comb begin
        // Downstream D-mem.
        m_dreq_o = '0;
        if (d_pass) m_dreq_o = c_dreq_i;
        else if (ob_v_q && !ob_peri_q) begin
            m_dreq_o.wvalid = 1'b1;
            m_dreq_o.we     = ob_we_q;
            m_dreq_o.addr   = ob_addr_q;
            m_dreq_o.wdata  = ob_wdata_q;
            m_dreq_o.wstrb  = ob_wstrb_q;
            m_dreq_o.rready = 1'b1;
        end else if (w_port) begin
            m_dreq_o.wvalid = 1'b1;
            m_dreq_o.addr   = w_addr_q;
            m_dreq_o.wstrb  = '1;
            m_dreq_o.rready = 1'b1;
        end else if (rd_pend_q || (w_state_q == W_WAIT)) m_dreq_o.rready = 1'b1;

        // Downstream peri bridge.
        m_preq_o = '0;
        if (d_pass) m_preq_o = c_preq_i;
        else if (ob_v_q && ob_peri_q) begin
            m_preq_o.wvalid = 1'b1;
            m_preq_o.we     = ob_we_q;
            m_preq_o.addr   = ob_addr_q;
            m_preq_o.wdata  = ob_wdata_q;
            m_preq_o.wstrb  = ob_wstrb_q;
            m_preq_o.rready = 1'b1;
        end else if (rd_pend_q && rd_peri_q) m_preq_o.rready = 1'b1;

        // Core D-mem response.
        c_drsp_o = '0;
        if (d_pass) c_drsp_o = m_drsp_i;
        else begin
            c_drsp_o.wready = d_accept;
            c_drsp_o.rvalid = rd_pend_q && (rd_peri_q ? m_prsp_i.rvalid : m_drsp_i.rvalid);
            c_drsp_o.rdata  = rd_peri_q ? m_prsp_i.rdata : m_drsp_i.rdata;
        end
        // Core peri response: pass-through only.
        c_prsp_o = '0;
        if (d_pass) c_prsp_o = m_prsp_i;
    end

    wire ob_hs = ob_v_q && (ob_peri_q ? m_prsp_i.wready : m_drsp_i.wready);
    wire rd_done = rd_pend_q && (rd_peri_q ? m_prsp_i.rvalid : m_drsp_i.rvalid);

    // =================================================================
    // I side
    // =================================================================
    logic            is_v_q;  // stage holds a request
    logic [XLEN-1:0] is_va_q;
    logic            if_v_q;  // stage request resolved as a fault
    logic            if_pf_q;
    logic            i_walking_q;
`ifdef VERILATOR
    logic [     1:0] ic_out_q;  // reference only, see i_inject
`endif

    logic            ihit;
    tlbe_t           ient;
    always_comb begin
        ihit = 1'b0;
        ient = '0;
        for (int k = 0; k < ITLB_N; k++)
            if (!ihit && tlb_match(itlb_q[k], is_va_q[31:12])) begin
                ihit = 1'b1;
                ient = itlb_q[k];
            end
    end
    wire i_perm = perm_ok(ient, 1'b1, 1'b0, priv_i);
    wire i_stage_live = is_v_q && !if_v_q && !i_walking_q && i_xlate;
    wire [XLEN-1:0] i_pa = tlb_pa(ient, is_va_q);
    wire i_range_af = ((IMEM_ADDR_W < 32) && (|(i_pa >> IMEM_ADDR_W))) || pmp_i_deny_i;
    assign pmp_i_pa_o = i_pa;
    wire i_send = i_stage_live && ihit && i_perm && !i_range_af;
    wire i_walk_req = i_stage_live && !ihit;
    wire i_fault_now = i_stage_live && ihit && (!i_perm || i_range_af);
    wire i_fault_pf_now = !i_perm;
    // A stage request left over from a mode change belongs to a killed path:
    // answer it (as a fault) without walking.
    wire i_stale = is_v_q && !if_v_q && !i_walking_q && !i_xlate;
    // A fault answers the stage's request only after every older I-mem
    // response: with the stage holding a request that never reached the
    // I-mem, "nothing older outstanding" is fetch's count being exactly 1.
    // That count is a flop. A counter of I-mem handshakes here (ic_out_q,
    // kept below for an equivalence check in simulation) had fetch's
    // in-cycle redirect -> I-cache ready -> handshake on its D input, in
    // every mode (soc-r8v: -3.58 ns).
    wire i_inject = if_v_q && (fe_inflight_i == 2'd1);
    wire i_pass = !i_xlate && !is_v_q;

    always_comb begin
        m_ireq_o        = '0;
        m_ireq_o.rready = c_ireq_i.rready;
        c_irsp_o        = '0;
        if (i_pass) begin
            m_ireq_o.valid = c_ireq_i.valid;
            m_ireq_o.addr  = c_ireq_i.addr;
            c_irsp_o.ready = m_irsp_i.ready;
        end else begin
            m_ireq_o.valid = i_send;
            m_ireq_o.addr  = i_pa;
            c_irsp_o.ready = !is_v_q && i_xlate;
        end
        c_irsp_o.rvalid = m_irsp_i.rvalid || i_inject;
        c_irsp_o.rdata  = m_irsp_i.rdata;
    end
    // Split readies for fetch's launch (soc-r9v): the same mux as
    // c_irsp_o.ready, but over the I-mem's two flop-only readies, so the
    // fetch address no longer crosses this mux into the I-cache's region
    // decode and back. i_pass / is_v_q / i_xlate are flops or CSR-derived.
    // In translate mode the I-mem sees the PHYSICAL address while fetch
    // selects with the VIRTUAL bit -- harmless, both answers are the same.
    wire i_own_rdy = !is_v_q && i_xlate;
    assign c_irdy_c_o  = i_pass ? m_irdy_c_i : i_own_rdy;
    assign c_irdy_nc_o = i_pass ? m_irdy_nc_i : i_own_rdy;

    assign c_ifault_o    = i_inject;
    assign c_ifault_pf_o = if_pf_q;

    wire i_take = !i_pass && c_ireq_i.valid && !is_v_q && i_xlate;
    // The I-mem's ready for the translated send, from its flop-only split
    // readies and the translated address (TLB + is_va_q, no fetch input).
    wire i_send_rdy = i_pa[IFETCH_NC_BIT] ? m_irdy_nc_i : m_irdy_c_i;
    wire i_cache_hs = m_ireq_o.valid && m_irsp_i.ready;
    wire i_cache_rsp = m_irsp_i.rvalid && c_ireq_i.rready;
    wire i_inject_hs = i_inject && c_ireq_i.rready;

    // =================================================================
    // Walker
    // =================================================================
    wire        w_start_d = (w_state_q == W_IDLE) && !w_done_q && d_walk_req;
    wire        w_start_i = (w_state_q == W_IDLE) && !w_done_q && !d_walk_req && i_walk_req;
    wire [XLEN-1:0] w_start_va = w_start_d ? c_dcap_i.addr : is_va_q;
    wire [21:0] satp_ppn = satp_i[21:0];
    wire [XLEN-1:0] w_l1_addr = {satp_ppn[19:0], w_start_va[31:22], 2'b00};
    wire        w_l1_af = (satp_ppn[21:20] != 2'b00) || w_l1_addr[PERI_ADDR_BIT];

    wire [XLEN-1:0] pte = m_drsp_i.rdata;
    wire        pte_v = pte[0], pte_r = pte[1], pte_w = pte[2], pte_x = pte[3];
    wire        pte_u = pte[4], pte_a = pte[6], pte_d = pte[7];
    wire [21:0] pte_ppn = pte[31:10];
    wire        pte_rsp = (w_state_q == W_WAIT) && m_drsp_i.rvalid;
    wire        pte_leaf = pte_r || pte_x;
    wire        pte_bad = !pte_v || (!pte_r && pte_w) || (!pte_leaf && !w_l1_q) ||
        (pte_leaf && w_l1_q && (pte_ppn[9:0] != 10'd0));
    wire        pte_ad_pf = pte_leaf && (!pte_a || (w_st_q && !pte_d));
    wire        pte_af = pte_ppn[21:20] != 2'b00;
    wire [XLEN-1:0] w_l0_addr = {pte_ppn[19:0], w_va_q[21:12], 2'b00};
    wire        w_l0_af = w_l0_addr[PERI_ADDR_BIT];
    wire        pte_fill = pte_rsp && pte_leaf && !pte_bad && !pte_ad_pf && !pte_af;
    wire        pte_next = pte_rsp && !pte_leaf && !pte_bad && !pte_af && !w_l0_af;

    tlbe_t new_e;
    always_comb begin
        new_e      = '0;
        new_e.v    = 1'b1;
        new_e.vpn  = w_va_q[31:12];
        new_e.mega = w_l1_q;
        new_e.ppn  = pte_ppn[19:0];
        new_e.r    = pte_r;
        new_e.w    = pte_w;
        new_e.x    = pte_x;
        new_e.u    = pte_u;
        new_e.d    = pte_d;
    end
    // Entries the new one overlaps are dropped first (no multi-hit).
    function automatic logic overlaps(input tlbe_t e);
        return e.v && (e.vpn[19:10] == new_e.vpn[19:10]) &&
            (e.mega || new_e.mega || (e.vpn[9:0] == new_e.vpn[9:0]));
    endfunction

    // =================================================================
    // Sequential
    // =================================================================
    always_ff @(posedge clk_i) begin
        if (!rstn_i) begin
            for (int k = 0; k < ITLB_N; k++) itlb_q[k] <= '0;
            for (int k = 0; k < DTLB_N; k++) dtlb_q[k] <= '0;
            irr_q        <= '0;
            drr_q        <= '0;
            w_state_q    <= W_IDLE;
            w_for_i_q    <= 1'b0;
            w_st_q       <= 1'b0;
            w_l1_q       <= 1'b0;
            w_nofill_q   <= 1'b0;
            w_va_q       <= '0;
            w_addr_q     <= '0;
            w_done_q     <= 1'b0;
            w_done_i_q   <= 1'b0;
            w_fault_q    <= 1'b0;
            w_pf_q       <= 1'b0;
            dres_v_q     <= 1'b0;
            dres_fault_q <= 1'b0;
            dres_pf_q    <= 1'b0;
            dres_pa_q    <= '0;
            d_walking_q  <= 1'b0;
            ob_v_q       <= 1'b0;
            ob_we_q      <= 1'b0;
            ob_peri_q    <= 1'b0;
            ob_addr_q    <= '0;
            ob_wdata_q   <= '0;
            ob_wstrb_q   <= '0;
            rd_pend_q    <= 1'b0;
            rd_peri_q    <= 1'b0;
            is_v_q       <= 1'b0;
            is_va_q      <= '0;
            if_v_q       <= 1'b0;
            if_pf_q      <= 1'b0;
            i_walking_q  <= 1'b0;
        end else begin
            // ---------------- walker ----------------
            w_done_q <= 1'b0;
            unique case (w_state_q)
                W_IDLE:
                if (w_start_d || w_start_i) begin
                    w_for_i_q  <= w_start_i;
                    w_st_q     <= w_start_d && d_st;
                    w_va_q     <= w_start_va;
                    w_l1_q     <= 1'b1;
                    w_nofill_q <= flush_i;
                    w_addr_q   <= w_l1_addr;
                    if (w_l1_af) begin
                        w_done_q   <= 1'b1;
                        w_done_i_q <= w_start_i;
                        w_fault_q  <= 1'b1;
                        w_pf_q     <= 1'b0;
                    end else w_state_q <= W_REQ;
                end
                W_REQ:
                if (pmp_w_deny_i) begin
                    // PMP-denied PTE address: an access fault, never issued.
                    w_state_q  <= W_IDLE;
                    w_done_q   <= 1'b1;
                    w_done_i_q <= w_for_i_q;
                    w_fault_q  <= 1'b1;
                    w_pf_q     <= 1'b0;
                end else if (w_port && m_drsp_i.wready) w_state_q <= W_WAIT;
                W_WAIT:
                if (pte_rsp) begin
                    if (pte_next) begin
                        w_l1_q    <= 1'b0;
                        w_addr_q  <= w_l0_addr;
                        w_state_q <= W_REQ;
                    end else begin
                        w_state_q  <= W_IDLE;
                        w_done_q   <= 1'b1;
                        w_done_i_q <= w_for_i_q;
                        w_fault_q  <= !pte_fill;
                        w_pf_q     <= pte_bad || pte_ad_pf;
                        if (pte_fill && !w_nofill_q && !flush_i) begin
                            if (w_for_i_q) begin
                                for (int k = 0; k < ITLB_N; k++)
                                    if (overlaps(itlb_q[k])) itlb_q[k].v <= 1'b0;
                                itlb_q[irr_q] <= new_e;
                                irr_q         <= irr_q + 1'b1;
                            end else begin
                                for (int k = 0; k < DTLB_N; k++)
                                    if (overlaps(dtlb_q[k])) dtlb_q[k].v <= 1'b0;
                                dtlb_q[drr_q] <= new_e;
                                drr_q         <= drr_q + 1'b1;
                            end
                        end
                    end
                end
                default: w_state_q <= W_IDLE;
            endcase
            if (flush_i) w_nofill_q <= 1'b1;

            // ---------------- D side ----------------
            if (w_start_d) d_walking_q <= 1'b1;
            if (w_done_q && !w_done_i_q) begin
                d_walking_q <= 1'b0;
                if (w_fault_q && c_dv) begin
                    dres_v_q     <= 1'b1;
                    dres_fault_q <= 1'b1;
                    dres_pf_q    <= w_pf_q;
                end
            end else if (d_lookup && d_usable) begin
                dres_v_q     <= 1'b1;
                dres_fault_q <= !d_perm || d_af || pmp_d_deny_i;
                dres_pf_q    <= !d_perm;
                dres_pa_q    <= d_pa;
            end
            if (c_dfault_o || d_accept || !c_dv) dres_v_q <= 1'b0;

            if (d_accept) begin
                ob_v_q     <= 1'b1;
                ob_we_q    <= c_dcap_i.we;
                ob_peri_q  <= dres_pa_q[PERI_ADDR_BIT];
                ob_addr_q  <= dres_pa_q;
                ob_wdata_q <= c_dcap_i.wdata;
                ob_wstrb_q <= c_dcap_i.wstrb;
            end else if (ob_hs) ob_v_q <= 1'b0;
            if (ob_hs && !ob_we_q) begin
                rd_pend_q <= 1'b1;
                rd_peri_q <= ob_peri_q;
            end else if (rd_done) rd_pend_q <= 1'b0;

            // ---------------- I side ----------------
            if (i_take) begin
                is_v_q  <= 1'b1;
                is_va_q <= c_ireq_i.addr;
            end
            if (w_start_i) i_walking_q <= 1'b1;
            if (w_done_q && w_done_i_q) begin
                i_walking_q <= 1'b0;
                if (w_fault_q) begin
                    if_v_q  <= 1'b1;
                    if_pf_q <= w_pf_q;
                end
            end
            if (i_fault_now || i_stale) begin
                if_v_q  <= 1'b1;
                if_pf_q <= i_fault_now && i_fault_pf_now;
            end
            // is_v_q is 0 whenever the pass-through drives the I-mem, so the
            // clear uses the translated send only (no pass-through handshake
            // on this flop's D input).
            // The ready is the I-mem's split one, selected by the stage's own
            // physical address (D77): when i_send is high the I-mem address
            // IS i_pa, so this equals m_irsp_i.ready -- but m_irsp_i.ready is
            // selected by m_ireq_o.addr, which synthesis cannot tell from the
            // pass-through address, i.e. fetch's issue address and through it
            // the decode predictor's target adder. That was soc-r18v's worst
            // path (head_q -> pred_dir_target[23] -> is_v_q, +0.649 ns).
            if (i_send && i_send_rdy) is_v_q <= 1'b0;
            if (i_inject_hs) begin
                is_v_q <= 1'b0;
                if_v_q <= 1'b0;
            end

            // ---------------- flush ----------------
            if (flush_i) begin
                for (int k = 0; k < ITLB_N; k++) itlb_q[k].v <= 1'b0;
                for (int k = 0; k < DTLB_N; k++) dtlb_q[k].v <= 1'b0;
            end
        end
    end

`ifdef VERILATOR
    // Reference count of I-mem requests outstanding, any mode: i_inject's
    // old definition, checked against the flop-only one above.
    always_ff @(posedge clk_i)
        if (!rstn_i) ic_out_q <= 2'd0;
        else ic_out_q <= ic_out_q + {1'b0, i_cache_hs} - {1'b0, i_cache_rsp};
    always_ff @(posedge clk_i)
        if (rstn_i && if_v_q)
            assert ((ic_out_q == 2'd0) == (fe_inflight_i == 2'd1))
            else $fatal(1, "mmu: fetch inflight %0d vs I-mem outstanding %0d",
                        fe_inflight_i, ic_out_q);

    // The core never abandons a request the MMU has started translating:
    // a mem op is not preempted, and de_i is held until it retires or traps.
    always_ff @(posedge clk_i)
        if (rstn_i) begin
            assert (!(d_walking_q && !c_dv && !w_done_q))
            else $fatal(1, "mmu: D request dropped during its walk");
            assert (!(i_cache_hs && i_inject))
            else $fatal(1, "mmu: fault injected while an I-mem response is owed");
            assert (!(ic_out_q == 2'd3))
            else $fatal(1, "mmu: more than two I-mem requests outstanding");
            // D77: the translated send's ready from the split readies equals
            // the I-mem's single ready whenever it is used.
            assert (!i_send || (i_send_rdy == m_irsp_i.ready))
            else $fatal(1, "mmu: D77 split ready %0d vs ready %0d (pa=%08x)",
                        i_send_rdy, m_irsp_i.ready, i_pa);
        end
`endif

endmodule

`resetall
