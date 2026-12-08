`resetall
`timescale 1ns / 1ps
`default_nettype none

import rv32_pkg::*;

/**
 * PMP check (privileged spec 3.7): one physical address against the PMP_N
 * entries held in csr_regfile. Purely combinational; the CPU top
 * instantiates one per access port (fetch, execute, and with SV32_EN the
 * MMU's I / D / walker):
 *
 *   fetch    req_pc_q (the oldest in-flight read; checked on its response)
 *   execute  the live EA in the capture cycle; execute LATCHES the verdict
 *            (pmp_deny_q, beside mem_addr_q) and only the flop reaches
 *            control. Checking mem_addr_q here instead put this compare
 *            on the bus-request / retire path (PnR mcu-r10-pmp, -1 ns).
 *   MMU      the translated PA of the I stage / the D lookup, and the
 *            walker's PTE address (w_addr_q), the last one as an S read.
 *
 * Matching is per granule: the address and every bound are compared at
 * bits [31:G+2], so an access that lies inside one granule (every access
 * this core makes: aligned <= 4-byte data, 8-byte-aligned fetch blocks
 * with G >= 1) matches an entry exactly when it lies wholly inside it, and
 * the "partially matching access fails" rule cannot arise.
 *
 *   TOR    pmpaddr[i-1] <= a < pmpaddr[i] (lower bound 0 for entry 0), both
 *          bounds with bits [G-1:0] cleared, as they read back.
 *   NA4    a == pmpaddr[i] (only reachable with G = 0).
 *   NAPOT  pmpaddr[i] with bits [G-2:0] set (as it reads back); the
 *          trailing ones give the size: care = ~(v ^ (v + 1)).
 *
 * The lowest-numbered matching entry decides. M is allowed unless that
 * entry is locked (then R/W/X apply to M too); S and U need a matching
 * entry with the permission. No match: M allowed, S/U denied (only ever
 * instantiated with PMP_N > 0). Each of r_i / w_i / x_i that is set must
 * be permitted (an AMO asks for r and w together).
 *
 * pmpaddr is RV32's address[33:2]; this core's physical addresses are 32
 * bits, so they are compared as {2'b00, pa[31:2]}.
 */
module pmp_check #(
    parameter int PMP_N = rv32_pkg::PMP_N,
    parameter int PMP_G = rv32_pkg::PMP_G
) (
    // Sized for at least one entry so the ports exist with PMP_N = 0.
    input  wire [ ((PMP_N>0)?PMP_N : 1)*8-1:0] cfg_i,   // pmpNcfg bytes, entry i at [8i +: 8]
    input  wire [((PMP_N>0)?PMP_N : 1)*32-1:0] addr_i,  // pmpaddrN raw, entry i at [32i +: 32]
    input  wire [                    XLEN-1:0] pa_i,
    input  wire [                         1:0] priv_i,  // effective privilege of the access
    input  wire                                r_i,
    input  wire                                w_i,
    input  wire                                x_i,
    output wire                                deny_o
);
    localparam int PNW = (PMP_N > 0) ? PMP_N : 1;
    // Granule masks in pmpaddr units (address bits [33:2]).
    localparam logic [31:0] TOR_MASK = ~((32'd1 << PMP_G) - 32'd1);  // [G-1:0] = 0
    localparam logic [31:0] NAPOT_ONES = (PMP_G >= 2) ? ((32'd1 << (PMP_G - 1)) - 32'd1) : 32'd0;

    wire [31:0] wa = {2'b00, pa_i[31:2]} & TOR_MASK;

    logic [PNW-1:0] lt;  // wa < pmpaddr[i] (TOR upper bound of i, lower of i+1)
    logic [PNW-1:0] match;

    always_comb begin
        for (int i = 0; i < PNW; i++) begin
            logic [ 7:0] c;
            logic [31:0] a_tor;
            logic [31:0] a_nap;
            logic [31:0] care;
            c        = cfg_i[8*i+:8];
            a_tor    = addr_i[32*i+:32] & TOR_MASK;
            a_nap    = addr_i[32*i+:32] | NAPOT_ONES;
            care     = ~(a_nap ^ (a_nap + 32'd1));
            lt[i]    = wa < a_tor;
            match[i] = 1'b0;
            unique case (c[4:3])
                2'b01:   match[i] = ((i == 0) ? 1'b1 : !lt[(i>0)?i-1 : 0]) && lt[i];  // TOR
                2'b10:   match[i] = (PMP_G == 0) && (wa == addr_i[32*i+:32]);  // NA4
                2'b11:   match[i] = ((wa ^ a_nap) & care & TOR_MASK) == 32'd0;  // NAPOT
                default: match[i] = 1'b0;  // OFF
            endcase
            if (PMP_N == 0) match[i] = 1'b0;
        end
    end

    logic allow;
    always_comb begin
        logic       found;
        logic [7:0] c;
        found = 1'b0;
        c     = 8'd0;
        for (int i = 0; i < PNW; i++) begin
            if (!found && match[i]) begin
                found = 1'b1;
                c     = cfg_i[8*i+:8];
            end
        end
        if (!found) begin
            allow = (priv_i == PRIV_M);
        end else begin
            allow = ((priv_i == PRIV_M) && !c[7]) ||
                ((!r_i || c[0]) && (!w_i || c[1]) && (!x_i || c[2]));
        end
    end

    assign deny_o = (PMP_N != 0) && !allow;

endmodule

`resetall
