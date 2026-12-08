`resetall
`timescale 1ns / 1ps
`default_nettype none

package rv32_pkg;

    // Selects the Gowin hardware build. Its ONE consumer is the `ifdef GOWIN
    // in top_module.sv that instantiates the rPLL primitive; undefined, that
    // block falls through to `assign clk_core = clk_i`, the 25 MHz bypass.
    //
    // It lives here, not in the project file, so the board build cannot be
    // configured differently from the package that feeds it -- the same
    // single-source-of-truth reason UART_CLK_HZ and the A/B knobs are here.
    //
    // Two properties to keep in mind, because a `define is not package-scoped
    // and does not behave like the localparams around it:
    //   * It leaks to every file compiled AFTER this one in the same
    //     compilation unit. That is exactly why top_module sees it. It also
    //     means any future `ifdef GOWIN in a file the SIM compiles would
    //     silently take the hardware branch -- sim_top's file list includes
    //     this package. Today nothing else tests it, and sim never compiles
    //     top_module.sv, so the sim is unaffected.
    //   * top_module.sv opens with `resetall, which resets compiler
    //     directives. That it still works is not theory: the 2026-09-14
    //     GowinSynthesis run placed the rPLL (pll/CLKOUT on PLL_L[1], the
    //     clk_core generated clock at 20 ns), so the macro does survive into
    //     that file under this toolchain.
    `define GOWIN

    localparam int unsigned XLEN = 32;
    localparam int unsigned STRB_WIDTH = XLEN / 8;

    // Core clock, and the frequency the board UART divides down to hit
    // UART_BAUD. MUST track the rPLL settings in top_module: changing one
    // without the other puts the serial line at the wrong baud, which on a
    // board looks exactly like a dead core. See the note above the rPLL
    // instance in top_module.sv, which owns the derivation.
    localparam int unsigned UART_CLK_HZ = 50_000_000;
    // BOARD baud. Not the simulation's: sim_top defaults to 10 MBaud (5
    // clocks per bit) to keep runs short and overrides this through its own
    // parameter, so do NOT copy the sim default here -- at 50 MHz it makes
    // BAUDDIV 4 and nothing on a real serial line can read it.
    localparam int unsigned UART_BAUD = 115200;

    // Branch-predictor enable A/B knob: -GBP_EN=0 disables prediction and
    // reproduces the pre-predictor core exactly (the baseline). Default 1.
    localparam int unsigned BP_EN = 1;

    // MUL structure A/B knob (see alu.sv). Functionally identical either way,
    // so this is a timing knob only -- the retire stream must not move.
    //
    // THE VERDICT ON THIS KNOB REVERSED, and the reversal is the lesson.
    // On the 2026-09-01 tree, 1 cost 2.52 ns (PnR ladder 49.6 -> 44.1 MHz;
    // alu.sv has the per-cell breakdown) and 0 shipped. On the 2026-09-14
    // FROZEN tree, 1 ships and the design closed at 53.259 MHz -- because the
    // ALU is no longer on any of the 25 worst setup paths. No DSP, no lsu_ea
    // adder, no wb_data mux, no regfile startpoint appears in the setup
    // report at all; all 25 start at a fetch buffer head_q bit and end in
    // decode, fetch, or the I-mem address pins. The register file appears
    // only in HOLD paths (de_q.rd -> regs ADA, +0.211 ns).
    //
    // So the -2.52 ns was real and is now worth nothing: it was delay on a
    // path that stopped binding. Same rule as PnR run 6 (1.92 ns removed from
    // the D-mem address mux for zero gain), pointing the other way. A knob
    // measured against one limiter says nothing once the limiter moves --
    // re-measure, do not inherit the verdict.
    localparam int unsigned MUL_SHARED_DSP = 1;

    // PHT lookup placement A/B knob: -GBP_PUSH_LOOKUP=0 reads the PHT at
    // decode with the live GHR (the original form); 1 reads it at
    // instruction-buffer push time and carries the bit in the entry. Unlike
    // MUL_SHARED_DSP this one DOES move the retire stream -- the push-time
    // read sees a slightly older GHR, so predictions differ.
    //
    // 1 SHIPS as of 2026-09-14, but it is worth nothing on its own: measured
    // alone at BP_PHT_DEPTH=128 it moved CoreMark by 0.00 CM/MHz and cost
    // 3 MHz of Fmax (53.096 -> 50.059). Its whole value is taking the array
    // read off the decode -> fetch redirect path, which is what makes
    // BP_PHT_DEPTH=512 affordable. Enable the two together or neither.
    localparam int unsigned BP_PUSH_LOOKUP = 1;

    // -GEXEC_REDIR_INCYCLE=1 has an execute redirect also launch its read in
    // the redirect cycle (the 2026-08-31 form); 0 waits for pc_q and costs
    // 1 cycle per mispredict / trap / mret. 1 SHIPS as of 2026-09-14.
    //
    // It was 0 from 2026-09-01 (plan item 1e) because PnR run 2 put all eight
    // worst paths on regfile -> forward -> JALR adder -> branch_target ->
    // issue_addr -> u_imem AD[*], i.e. the register file reaching a BSRAM
    // address pin. On the frozen tree that leg is gone: the only paths
    // reaching u_imem AD[*] start at a fetch head_q bit and arrive through
    // pred_dir_target (src_pc + pred_imm), which is PC- and flop-derived, and
    // they sit at +1.637 ns or better. The rule item 1e established still
    // holds -- only a flop-or-PC-derived address belongs on issue_addr -- it
    // is simply no longer violated, so the cycle can be taken back.
    //
    // Cycle effect, same images: CoreMark 2.33 -> 2.37 CM/MHz, Dhrystone
    // 52.02 -> 52.40 DMIPS, quicksort +2.9% when off. An earlier note here
    // paired those with a 52.890 -> 50.065 MHz Fmax DROP measured 2026-09-03.
    // That was a different netlist (before the parametric xbar and
    // GPIO/PLIC) and the sign did not survive re-measurement on this tree --
    // do not carry it forward.
    localparam int unsigned EXEC_REDIR_INCYCLE = 1;

    // LSU launch shape. 1 = an aligned D-mem LOAD launches live from
    // alu_result (one cycle cheaper per load); 0 = every bus op captures into
    // flops first, which is the pre-2026-09-01 LSU and the shape that closed
    // 50 MHz at +0.093 ns and ran CoreMark on silicon. See execute_stage.sv.
    localparam int unsigned LSU_LIVE_LOAD = 1;

    // Fetch buffer-head select shape (fetch_stage.sv, 2026-11-27). 1 =
    // head+1 registered and the head/head+1 indices replicated per read
    // group, aimed at the head_q fanout that starts every worst setup path
    // of MCU run 8 and soc-r2. Behaviour-identical (asserted in sim, cycle
    // counts unchanged). 0 until a PnR run measures it: one variable per
    // run, and soc-r4 isolates the SD boot change.
    localparam int unsigned FE_HEAD_REG = 0;

    // Fetch buffer outputs registered (fetch_stage.sv FE_OUT_REG, D80,
    // 2026-12-07): the head and head+1 entries decode reads are flops
    // instead of an 8:1 read addressed by head_q. Behaviour-identical
    // (asserted in sim). Aimed at the head_q -> decoder cone that starts
    // every worst path of soc-r20v..r24v. FE_OUT_REG is the MCU / module
    // default (the MCU top was never PnR'd with it); the SoC top and sim_soc
    // use SOC_FE_OUT_REG, which ships 1 (soc-r34v: +2.269 ns with
    // CACHE_HIT_LAT2=3, 0 cycles of CPI). PnR A/B on the SoC: PKG_SET=
    // "SOC_FE_OUT_REG=0".
    localparam int unsigned FE_OUT_REG = 0;
    localparam int unsigned SOC_FE_OUT_REG = 1;

    // With SV32_EN: does decode's predicted redirect still launch the fetch
    // in its own cycle (fetch_stage PRED_REDIR_INCYCLE)? Ignored without the
    // MMU, which always keeps the in-cycle launch. 2026-12-05 A/B, S + SV32:
    //   1 = soc-r13v/r14v: +0.079 ns, CoreMark 418 234 cyc/iter (BSRAM, i10)
    //   0 = soc-r16v:      +0.643 ns, CoreMark 448 942 cyc/iter (+7.3%;
    //       quicksort 49 804 -> 53 115)
    // 0 takes the predictor's target adder off the I-cache request but costs
    // a cycle per predicted-taken branch, and still misses the +0.7 ns GO
    // line, so the shipping value stays 1.
    localparam int unsigned SV32_PRED_INCYCLE = 1;

    // SoC cache hit latency, accept -> rvalid (cache_cntrl HIT_LAT2, D79,
    // 2026-12-07), one bit per port: bit 0 = I cache, bit 1 = D cache.
    // A bit at 0 keeps 3 cycles on every hit, as every build before D79.
    // A bit at 1 gives 2 cycles on a hit the cache's line predictor vouched
    // for (rvalid from flops, rdata off the data BSRAMs through one
    // flop-selected 3:1 mux); other hits and all misses are unchanged.
    // Shipping 3 (I+D) with SOC_FE_OUT_REG=1 (soc-r34v: +2.269 ns; board
    // Linux CoreMark 59.95 it/s, +12.8 % over 3-cycle hits). Without the
    // registered fetch outputs, 3 closed at only +0.040 (soc-r21v). Ignored
    // by the MCU top.
    localparam int unsigned CACHE_HIT_LAT2 = 3;

    // Supervisor mode (linux-mmu, plan T3 = M11, 2026-12-04). 1 = S-mode,
    // medeleg/mideleg, the S CSRs, sret, MPRV/SUM/MXR, TVM/TSR/TW,
    // mcounteren/scounteren, sfence.vma (a nop until SV32_EN). 0 = the
    // linux-soc core (M + minimal U), cycle-identical to it. S_MODE_EN /
    // SV32_EN are the MCU / module defaults (0; sim A/B with -GS_MODE_EN=1).
    // The SoC top and sim_soc use SOC_S_MODE_EN / SOC_SV32_EN, which ship 1
    // (D82: the Sv32 MMU build is the SoC default). nommu SoC: sim
    // VPARAMS="-GS_MODE_EN=0 -GSV32_EN=0", PnR PKG_SET="SOC_S_MODE_EN=0
    // SOC_SV32_EN=0".
    localparam int unsigned S_MODE_EN = 0;
    localparam int unsigned SOC_S_MODE_EN = 1;

    // Sv32 translation (linux-mmu, plan T5 = M12). Needs S_MODE_EN = 1.
    // 1 = mmu.sv at the CPU ports (ITLB/DTLB + walker), satp.MODE writable,
    // sfence.vma flushes the TLBs and refetches, page faults 12/13/15. 0 =
    // satp Bare only and sfence.vma a nop, cycle-identical to the S core.
    // Sim A/B with -GSV32_EN=1 (together with -GS_MODE_EN=1). SoC: see
    // SOC_S_MODE_EN above.
    localparam int unsigned SV32_EN = 0;
    localparam int unsigned SOC_SV32_EN = 1;
    // TLB sizes (entries, power of two). Set by PnR, not by hit rate (D50).
    localparam int unsigned ITLB_N = 4;
    localparam int unsigned DTLB_N = 4;

    // Physical Memory Protection (docs/mgmt_core_plan.md section 1). PMP_N =
    // number of entries, 0..16 (pmpcfg0..3 / pmpaddr0..15 hold them; every
    // other pmp CSR in 0x3A0-0x3EF reads 0 and ignores writes). 0 = no PMP:
    // the pmp CSRs trap as illegal, exactly the core before PMP existed (the
    // checkers and their ports elaborate to constants). PMP_G = granularity
    // G of the privileged spec: the smallest region is 2^(G+2) bytes. It
    // must be >= 1 when PMP_N > 0: fetch reads aligned 8-byte blocks and
    // checks a block once (on the response, off req_pc_q), which is only
    // exact if no granule is smaller than a block. Consequence (spec): NA4
    // is not selectable, a write of A = NA4 reads back NAPOT (as Spike).
    // PMP_N / PMP_G are the MCU / module defaults; the SoC top and sim_soc
    // use SOC_PMP_N (0: OpenSBI probes PMP by the illegal-CSR trap and the
    // Linux SoC netlist stays as it was). Sim A/B: VPARAMS="-GPMP_N=0".
    localparam int unsigned PMP_N = 4;
    localparam int unsigned PMP_G = 1;
    localparam int unsigned SOC_PMP_N = 0;

    // Zilx (custom indexed loads under the standard AMO major opcode). 1 on
    // `main`, where firmware may use it; 0 on the Linux branch (`linux-soc`),
    // where no toolchain emits it and the opcode belongs to the A extension.
    // The encodings do not collide (Zilx funct5 10010 / 11010 are unused by
    // A, Zabha and Zacas), so this is a scope decision, not a decode
    // conflict. Decided 2026-11-22 (docs/linux_progress.md).
    localparam int unsigned ZILX_EN = 0;

    // ---------------------------------------------------------------
    // Branch-predictor geometry. One place, because three files have to
    // agree: branch_predictor.sv sizes the PHT/GHR from it, and the
    // bp_lookup_rsp_t / bp_train_t / de_t index fields below are all
    // BP_PHT_IDX_W wide (the gshare index snapshot rides D/E to resolve).
    // BP_GHR_W must equal BP_PHT_IDX_W: the gshare index is
    // pc[BP_PHT_IDX_W:1] ^ ghr, a full-width xor with no padding on either
    // side, and the push-time lookup slices ghr the same way.
    //
    // 512 entries x 2 bits, 9 bits of global history, as of the 2026-09-14
    // freeze. DEPTH STOPPED BEING A TIMING PARAMETER when BP_PUSH_LOOKUP went
    // to 1: the array is read at instruction-buffer push time off req_pc_q /
    // pc_q (flops, a whole cycle to themselves) and decode reads a flop out
    // of the buffer entry, so the read no longer feeds fetch's launch and
    // inflight logic in the same cycle. Enable the two together or neither --
    // at BP_PUSH_LOOKUP=0 a 512-entry table measured pht_index -> read output
    // at 6.1 ns, 3.36 ns of it pure routing, and landed that path at
    // -1.024 ns (2026-08-31), which is what forced the resize to 128.
    //
    // Measured CoreMark cost of shrinking it (ITERATIONS=4, -O3):
    //   512 x 9 -> 2004284 ticks, 18608 mispredicts
    //   256 x 8 -> 2010433 ticks, 23601 mispredicts   (+0.31% cycles)
    //   128 x 7 -> 2017387 ticks, 24944 mispredicts   (+0.65% cycles)
    // On the frozen build 512 x 9 with push lookup measures 416331 cyc/iter
    // (2.40 CoreMark/MHz) against 128 x 7's 2.37, and Fmax 53.259 MHz.
    // The three localparams below plus nothing else need to change: the index
    // width and every struct field carrying it are derived from them.
    //
    // STORAGE, AND IT IS NOT WHAT THIS FILE USED TO CLAIM. The note here (and
    // in branch_predictor.sv) asserted the table is necessarily a flop array
    // behind a LUT mux because both reads are asynchronous and Gowin has no
    // async-read RAM. At 512 that is no longer what gets built: the PnR
    // report places u_cpu/u_bp/pht_q_pht_q_0_0_s on a BSRAM site with ADA[1:9]
    // address pins, while bp_train.pht_index[*] still fans out to 514 loads
    // and u_bp/n1326_3 to 513 -- i.e. synthesis replicated the array and put
    // at least one copy in block RAM. The plausible reading is that the train
    // read-modify-write (a registered index, read-then-write at one address)
    // maps to a read-before-write BSRAM port while the four asynchronous push
    // reads stay distributed. THAT IS INFERENCE, NOT VERIFIED -- a BSRAM read
    // output is registered and the RTL wants pht_train_ctr combinationally in
    // the write cycle, so a wrong inference here trains off a stale counter,
    // degrades prediction silently, and simulation cannot see it (sim runs the
    // RTL, not the netlist). Confirm against the .vg netlist and the synthesis
    // resource table before trusting a board run. See Open work in CLAUDE.md.
    //
    // The original 64x2 / 6-bit table was aliasing-bound, not history-bound:
    // a trace-driven model over the real retire streams put a 64-entry gshare
    // *behind* a 64-entry bimodal on CoreMark (7674 vs 6289 mispredicts).
    // 128 is the first size where the history pays for itself.
    //
    // GHR width == index width is deliberate: gshare xors the full history
    // into the full index, so a shorter GHR wastes index bits.
    localparam int unsigned BP_PHT_DEPTH = 512;
    localparam int unsigned BP_PHT_IDX_W = 9;  // $clog2(BP_PHT_DEPTH)
    localparam int unsigned BP_GHR_W = 9;  // == BP_PHT_IDX_W (full-width gshare)
    localparam int unsigned BP_RAS_DEPTH = 8;

    // ---------------------------------------------------------------
    // Peripheral address map. These are the single source of truth for
    // the peri xbar windows: the board top and the sim top pass them to
    // the parametric peri xbar (axi4_lite_xbar; both tops instantiate
    // N=8) rather than
    // repeating literals, so the map cannot drift between the two.
    //
    //   0x1000_0000 .. 0x1000_0FFF  UART   (axi4_lite_uart)
    //   0x1000_1000 .. 0x1000_2FFF  CLINT  (clint_timer)
    //   0x1000_3000 .. 0x1000_3FFF  MSIP   (msip_peri)
    //   0x1000_5000 .. 0x1000_5FFF  I2C    (axi4_lite_i2c)
    //   0x1000_6000 .. 0x1000_6FFF  SPI    (axi4_lite_spi)
    //   0x1000_7000 .. 0x1000_7FFF  GPIO   (axi4_lite_gpio)
    //   0x1000_8000 .. 0x1000_8FFF  PLIC   (axi4_lite_plic)
    //   0x1000_A000 .. 0x1000_BFFF  FFT    (axi4_lite_fft, 8 KiB)
    //
    // MSIP_PERI_ADDR: a write of bit[0] sets/clears mip.MSIP.
    // I2C/SPI: board and sim both instantiate them (sim ties the pins off).
    // GPIO: 4 pins; sim loops the pins back onto themselves (pull-up model).
    // PLIC: aggregates the peripheral level IRQs (UART/I2C/SPI/GPIO) into
    // meip; MSIP/MTIP stay direct (CLINT-style, outside the PLIC).
    // FFT: 8 KiB coprocessor window (CSR page + DATA page), see
    // axi4_lite_fft.sv; its DONE interrupt is PLIC source 5.
    // I2S: receive-only I2S slave (an external mic/codec supplies BCLK and
    // LRCK), RX FIFO + watermark interrupt, PLIC source 6.
    // 0x1000_4000..0x1000_4FFF is deliberately unmapped: it held an SDIO
    // controller that was dropped from this branch. 0x1000_9000..0x1000_9FFF
    // is unmapped too, so the FFT's 8 KiB window stays 8 KiB aligned. An
    // access to either gets a DECERR from the peri xbar.
    // ---------------------------------------------------------------
    // ===============================================================
    // LINUX-BRANCH PERIPHERAL MAP (linux-soc, M8, 2026-11-22). Five
    // windows, every one at an offset a mainline driver already knows, so
    // Linux and OpenSBI need no driver of ours:
    //
    //   0x1000_0000  4 KiB  UART   axi4_lite_uart16550  "ns16550a",
    //                                reg-shift 2, reg-io-width 4
    //   0x1000_6000  4 KiB  SPI    axi4_lite_spi        (boot loader only)
    //   0x1000_7000  4 KiB  GPIO   axi4_lite_gpio       (debug LEDs)
    //   0x1001_0000 64 KiB  CLINT  clint                "sifive,clint0"
    //                                msip +0, mtimecmp +0x4000, mtime +0xBFF8
    //   0x1040_0000  4 MiB  PLIC   axi4_lite_plic_sifive "sifive,plic-1.0.0"
    //
    // Each window is aligned to its own size (CLINT 64 KiB, PLIC 4 MiB), so
    // a window's offset is simply addr[size-1:0]. Everything else in
    // 0x1000_0000..0x1FFF_FFFF is unmapped and DECERRs, including
    // 0x1000_4000 (sw/isa/amo_ops relies on that hole).
    //
    // Dropped from this branch per the owner's decision (they stay on
    // `main`): the MCU CLINT pair (MTIMER @0x1000_1000 + MSIP @0x1000_3000),
    // the MCU PLIC (@0x1000_8000), I2C, the FFT coprocessor and the I2S
    // receiver. Their constants below are kept only so the unused source
    // files still elaborate; no top instantiates them here.
    // ===============================================================
    localparam logic [XLEN-1:0] UART_BASE = 32'h1000_0000;
    localparam logic [XLEN-1:0] UART_SIZE = 32'h0000_1000;
    localparam logic [XLEN-1:0] SPI_BASE = 32'h1000_6000;
    localparam logic [XLEN-1:0] SPI_SIZE = 32'h0000_1000;
    localparam logic [XLEN-1:0] GPIO_BASE = 32'h1000_7000;
    localparam logic [XLEN-1:0] GPIO_SIZE = 32'h0000_1000;
    localparam logic [XLEN-1:0] CLINT_BASE = 32'h1001_0000;
    localparam logic [XLEN-1:0] CLINT_SIZE = 32'h0001_0000;
    localparam logic [XLEN-1:0] PLIC_BASE = 32'h1040_0000;
    localparam logic [XLEN-1:0] PLIC_SIZE = 32'h0040_0000;
    // --- main-only peripherals, NOT instantiated on linux-soc ---
    localparam logic [XLEN-1:0] MTIMER_BASE = 32'h1000_1000;
    localparam logic [XLEN-1:0] MTIMER_SIZE = 32'h0000_2000;
    localparam logic [XLEN-1:0] MSIP_PERI_ADDR = 32'h1000_3000;
    localparam logic [XLEN-1:0] MSIP_PERI_SIZE = 32'h0000_1000;
    localparam logic [XLEN-1:0] I2C_BASE = 32'h1000_5000;
    localparam logic [XLEN-1:0] I2C_SIZE = 32'h0000_1000;
    // FFT coprocessor: 8 KiB, the only window in the map that is not 4 KiB.
    // It needs two 4 KiB pages -- CSR at +0x0000, the DATA view of the
    // CPU-owned sample buffer at +0x1000 (1024 complex words) -- and the
    // peripheral decodes the two on addr[12], so the base MUST stay 8 KiB
    // aligned. 0x1000_9000 is left unmapped to keep that alignment.
    localparam logic [XLEN-1:0] FFT_BASE = 32'h1000_A000;
    localparam logic [XLEN-1:0] FFT_SIZE = 32'h0000_2000;
    // I2S receiver (axi4_lite_i2s), 4 KiB. Sits above the FFT's 8 KiB
    // window, which ends at 0x1000_BFFF.
    localparam logic [XLEN-1:0] I2S_BASE = 32'h1000_C000;
    localparam logic [XLEN-1:0] I2S_SIZE = 32'h0000_1000;

    // ---------------------------------------------------------------
    // PLIC source IDs (bit positions in the PLIC's pending/enable
    // registers and in its irq_i input). ID 0 is reserved "no source"
    // (a CLAIM read returning 0 means "nothing pending"), so the first
    // real source is 1. Single source of truth for the tops' irq_i
    // concatenation and for firmware (see sw/peri/plic_gpio).
    // ---------------------------------------------------------------
    localparam int unsigned PLIC_SRC_N = 16;
    localparam int unsigned PLIC_SRC_UART = 1;
    localparam int unsigned PLIC_SRC_I2C = 2;
    localparam int unsigned PLIC_SRC_SPI = 3;
    localparam int unsigned PLIC_SRC_GPIO = 4;
    localparam int unsigned PLIC_SRC_FFT = 5;
    localparam int unsigned PLIC_SRC_I2S = 6;

    // ---------------------------------------------------------------
    // Bus address decode. The LSU steers its own accesses on
    // addr[PERI_ADDR_BIT]: =1 goes out the CPU's peri AXI4-Lite master
    // (UART / CLINT / MSIP / I2C / SPI / GPIO / PLIC / FFT / I2S), =0 goes
    // to the native D-mem.
    // Fetch has its own dedicated native I-mem port (Harvard), so no
    // crossbar splits memory from peripherals; the only xbar is the
    // parametric 1->9 peri mux at the board top. Default bit 28 (0x1000_0000+ is
    // peripheral), a conventional MMIO base.
    // Moveable here so the map lives in one place, not hardcoded in the
    // LSU or the board top.
    //
    // NOTE: the whole 0x1000_0000..0x1FFF_FFFF region routes to the peri
    // bus, but only the windows above are mapped. An access to the gap
    // gets a DECERR (SLVERR) from the peri xbar, not a hang.
    // ---------------------------------------------------------------
    localparam int unsigned PERI_ADDR_BIT = 28;

    typedef logic [STRB_WIDTH-1:0] strb_t;

    // ---------------------------------------------------------------
    // Native memory interface — split BY DIRECTION (AXI style): each
    // bundle carries one direction only, which is what makes it legal
    // as a packed struct passed through a single port. The channels
    // (request / read response) are mixed inside each bundle.
    //
    // Request launch handshake: req.wvalid && rsp.wready.
    // Read response handshake:  rsp.rvalid && req.rready.
    // ---------------------------------------------------------------

    // master -> bridge  (tutti gli OUTPUT del master)
    typedef struct packed {
        logic                  wvalid;  // request valid (launch)
        logic                  we;      // 1 = write, 0 = read
        logic [XLEN-1:0]       addr;    // byte address
        logic [XLEN-1:0]       wdata;   // write data (ignored if we=0)
        logic [STRB_WIDTH-1:0] wstrb;   // byte strobes; all-1 on a word store
        logic                  rready;  // master ready to accept read data
    } mem_req_t;

    // bridge -> master  (tutti gli INPUT del master)
    typedef struct packed {
        logic            wready;  // bridge accepts the request (= idle)
        logic            rvalid;  // read data valid this cycle
        logic [XLEN-1:0] rdata;   // read data
        logic            bvalid;  // write-ack valid this cycle (store retire)
    } mem_rsp_t;

    // ---------------------------------------------------------------
    // Instruction-fetch interface — read-only, 64-bit. The I-mem port is
    // widened to deliver two 32-bit words per access (3-4 with RVC), so it
    // cannot ride the XLEN-wide mem_req_t/mem_rsp_t (whose rdata is 32-bit).
    // Fetch issues aligned 8-byte reads; a read has no write side, so the
    // request carries only valid/addr/rready and the response only
    // ready/rvalid/rdata. D-mem and the peri bridge keep using mem_req_t /
    // mem_rsp_t above.
    // ---------------------------------------------------------------
    localparam int unsigned IFETCH_DW = 64;  // fetch word width (bytes 0..7)

    // Region-split I-side ready (timing, soc-r9v). Besides ifetch_rsp_t.ready
    // the I-mem side supplies two flop-only readies, one for a request whose
    // address bit IFETCH_NC_BIT is 0 (cached) and one for 1 (uncached), and
    // fetch picks between them with that address bit as its last 2:1. Must
    // equal yarv32_cache_pkg::SYS_MEM_BIT, the cache's cached/uncached split
    // (the cache folds CACHE_BYPASS into the cached ready itself). A memory
    // whose ready does not depend on the address (BSRAM, the MMU in
    // translate mode) ties both to its ready, which makes the bit a don't-care.
    localparam int unsigned IFETCH_NC_BIT = 23;

    typedef struct packed {
        logic            valid;   // request valid (launch a read)
        logic [XLEN-1:0] addr;    // byte address (8-byte aligned in steady state)
        logic            rready;  // master ready to accept read data
    } ifetch_req_t;

    typedef struct packed {
        logic                 ready;   // slave accepts the request (skid not full)
        logic                 rvalid;  // read data valid this cycle
        logic [IFETCH_DW-1:0] rdata;   // 64-bit read data
    } ifetch_rsp_t;

    // ---------------------------------------------------------------
    // Branch-predictor interface. Three bundles, split by direction (the
    // same convention as mem_req_t/mem_rsp_t and ifetch_req_t/ifetch_rsp_t):
    // one struct port per direction/source instead of a fan of individual
    // wires on decode / execute / the predictor. The predictor is a
    // combinational-lookup, resolve-trained block (see branch_predictor.sv).
    //
    //   bp_lookup_req_t : decode  -> predictor  (the CF instr at the head)
    //   bp_lookup_rsp_t : predictor -> decode   (PHT direction + RAS top)
    //   bp_train_t      : execute -> predictor  (one resolved CF instr)
    // ---------------------------------------------------------------
    // Decode -> predictor: the control-flow instruction decode is looking at
    // this cycle. The
    // predictor needs no kind bits to answer: the PHT entry and the RAS top
    // are both exported unconditionally and decode selects between them, so
    // the only other field is the return-lookup event used by the sim-only
    // RAS counters. It carries decode's consume condition (~stall & ~flush)
    // because lookup_req is a held level: a return sitting at the head across
    // an execute stall would otherwise be counted once per stall cycle.
    typedef struct packed {
        logic [XLEN-1:0] pc;           // PC of the control-flow instr (gshare index src)
        logic            ret_consume;  // a return lookup is consumed this cycle (stats only)
    } bp_lookup_req_t;

    // Fetch -> predictor: the PUSH-TIME lookup (BP_PUSH_LOOKUP=1). Fetch
    // presents the PC stamp of each 32-bit word it is about to push into the
    // instruction buffer -- up to two per cycle. Both PCs are combinational
    // off req_pc_q / pc_q, i.e. flops, so this read has a whole cycle to
    // itself instead of sitting on the decode -> fetch redirect path.
    typedef struct packed {
        logic [XLEN-1:0] pc0;  // PC stamp of the first word pushed this cycle
        logic [XLEN-1:0] pc1;  // PC stamp of the second (when two are pushed)
    } bp_push_req_t;

    // Predictor -> fetch: two direction bits per word, one for each halfword
    // slot the word can be decoded from (pc with bit[1]=0 and bit[1]=1), plus
    // the GHR snapshot both were read with. Fetch stores these in the buffer
    // entry; decode selects by src_pc[1] and recomputes the gshare index as
    // src_pc[BP_PHT_IDX_W:1] ^ ghr, which is the index the bits were read at.
    //
    // Two bits per word rather than one because a 32-bit buffer entry can be
    // decoded from either halfword: the low half normally, the high half after
    // a redirect into the middle of a word or when the RVC hold buffer carries
    // it. Reading both costs one extra PHT entry, not one extra port: the two
    // gshare indices differ in exactly their LSB (see the push lookup in
    // branch_predictor.sv), so they are an aligned pair.
    typedef struct packed {
        logic [BP_GHR_W-1:0] ghr;       // GHR snapshot both words were read with
        logic                pred0_lo;  // word 0, pc[1]=0
        logic                pred0_hi;  // word 0, pc[1]=1
        logic                pred1_lo;  // word 1, pc[1]=0
        logic                pred1_hi;  // word 1, pc[1]=1
    } bp_push_rsp_t;

    // Predictor -> decode: the looked-up prediction.
    typedef struct packed {
        logic                    pht_taken;  // PHT[counter].MSB (predict taken)
        logic                    ras_valid;  // RAS non-empty
        logic [XLEN-1:0]         ras_top;    // RAS top (predicted return target)
        logic [BP_PHT_IDX_W-1:0] pht_index;  // pc[IDX_W:1]^ghr snapshot (carried in de_t)
    } bp_lookup_rsp_t;

    // Execute -> predictor: training at resolve. Kind bits are mutually
    // exclusive; exactly the state for that kind updates. train_pht_index is
    // the de_t snapshot so the PHT update uses the history the branch was
    // predicted with. train_push_pc is pc-link, the return address for a push.
    typedef struct packed {
        logic                    valid;
        logic                    cond;       // conditional -> PHT sat-update + GHR shift
        logic                    call;       // call -> RAS push push_pc
        logic                    ret;        // return -> RAS pop
        logic                    taken;      // resolved taken outcome
        logic [BP_PHT_IDX_W-1:0] pht_index;
        logic [XLEN-1:0]         push_pc;
    } bp_train_t;

    // ---------------------------------------------------------------
    // Decode: opcodes, ALU/branch/source enums, and the D/E control
    // struct. RV32I + M + C + Zilx + Zicsr + Zifencei all decode AND
    // execute; nothing in this list is stubbed out as illegal any more.
    // ---------------------------------------------------------------

    // Major opcodes (instr[6:0]).
    localparam logic [6:0] OPC_LUI = 7'b0110111;
    localparam logic [6:0] OPC_AUIPC = 7'b0010111;
    localparam logic [6:0] OPC_JAL = 7'b1101111;
    localparam logic [6:0] OPC_JALR = 7'b1100111;
    localparam logic [6:0] OPC_BRANCH = 7'b1100011;
    localparam logic [6:0] OPC_LOAD = 7'b0000011;
    localparam logic [6:0] OPC_STORE = 7'b0100011;
    localparam logic [6:0] OPC_OP_IMM = 7'b0010011;
    localparam logic [6:0] OPC_OP = 7'b0110011;  // M is OPC_OP with funct7=0000001
    localparam logic [6:0] OPC_MISC_MEM = 7'b0001111;  // fence / fence.i (Zifencei), retire as nop
    localparam logic [6:0] OPC_SYSTEM = 7'b1110011;  // CSR (Zicsr) / ecall / ebreak / mret / wfi
    localparam logic [6:0] OPC_AMO = 7'b0101111;  // Zilx indexed loads

    // ALU operation (base RV32I + M extension + Zilx EA). 19 values -> 5 bits.
    typedef enum logic [4:0] {
        // -------- Base ALU operations --------
        ALU_ADD,
        ALU_SUB,
        ALU_SLL,
        ALU_SLT,
        ALU_SLTU,
        ALU_XOR,
        ALU_SRL,
        ALU_SRA,
        ALU_OR,
        ALU_AND,

        // -------- M extension (funct7 == 0000001) --------
        ALU_MUL,
        ALU_MULH,
        ALU_MULHSU,
        ALU_MULHU,
        ALU_DIV,
        ALU_DIVU,
        ALU_REM,
        ALU_REMU,

        // -------- Zilx indexed-load EA (RV32) --------
        // EA = base + (index << shamt). operand_a = rs2_data (base),
        // operand_b = rs1_data (index); shamt comes from de_t.mem_shamt
        // (0 unscaled, log2(access_size) scaled). The load itself is the
        // LSU's job (mem_read / WB_MEM); ALU_LX computes the address only.
        ALU_LX
    } alu_op_t;

    // Branch / jump type (JAL/JALR encoded here too — no separate flags).
    typedef enum logic [3:0] {
        BR_NONE,
        BR_BEQ,
        BR_BNE,
        BR_BLT,
        BR_BGE,
        BR_BLTU,
        BR_BGEU,
        BR_JAL,
        BR_JALR
    } branch_t;

    // ALU operand-A source. ALU_A_CSR is gone (2026-09-02): no opcode ever
    // produced it -- a Zicsr op's old value reaches rd through WB_CSR and the
    // RMW through csr_rdata_i directly, neither of which goes near the ALU --
    // and while it existed it hung csr_rdata_i off the operand-A mux, which
    // sits on regfile -> forward -> operand -> DSP, the design's worst path.
    typedef enum logic [1:0] {
        ALU_A_RS1,
        ALU_A_PC,
        ALU_A_RS2   // Zilx base (spec: rs2 = base, rs1 = index)
    } alu_src_a_t;
    // ALU operand-B source. Zilx reuses ALU_B_RS1 (the index, rs1) — the
    // <<shamt shift is keyed on alu_op==ALU_LX inside the ALU, not on this
    // enum, so a dedicated "shifted rs1" select is not needed.
    //
    // THREE values, and the width is what the timing is about (2026-09-02).
    // It used to hold five in 3 bits, which makes the operand-B mux an 8:1
    // tree -- three LUT levels -- in front of the MUL DSP, on the path that
    // limits the design (regfile -> forward -> operand -> DSP -> alu_result
    // -> wb_data). Two of the five were never produced by any opcode
    // (ALU_B_ZERO, and ALU_B_PC4 after the change below), so the mux is now a
    // 4:1 -- two levels -- and every input is a flop:
    //   ALU_B_PC4 existed only for JAL, whose alu_result is DISCARDED
    //     (wb_src=WB_PC4 takes pc_link directly, the redirect target comes
    //     from the separate branch_target adder, and JAL is not a memory or
    //     CSR op). JAL now selects ALU_B_IMM, so alu_result becomes pc+imm --
    //     still unread -- and pc_link, an adder output, leaves the mux.
    //   ALU_B_ZERO was dead from the start: decode's default is ALU_B_IMM.
    typedef enum logic [1:0] {
        ALU_B_RS1,
        ALU_B_IMM,
        ALU_B_RS2
    } alu_src_b_t;
    // Write-back source. WB_CSR writes the OLD CSR value to rd (Zicsr:
    // rd <- csr[addr] before the RMW side effect commits).
    typedef enum logic [1:0] {
        WB_ALU,
        WB_MEM,
        WB_PC4,
        WB_CSR
    } wb_src_t;
    // Memory access size.
    typedef enum logic [1:0] {
        MS_B,
        MS_H,
        MS_W
    } mem_size_t;
    // CSR access type (Zicsr subset).
    typedef enum logic [2:0] {
        CSR_NONE,
        CSR_RW,
        CSR_RS,
        CSR_RC,
        CSR_RWI,
        CSR_RSI,
        CSR_RCI
    } csr_op_t;

    // Branch-prediction source (which predictor produced a prediction). Rides
    // the D/E register so execute can compare the predicted direction/target
    // against the resolved one (mispredict) and so the sim counters attribute
    // hits/misses. PRED_NONE = no prediction was made (decode left it to
    // execute, the legacy path); PRED_DIRECT = unconditional JAL/c.j/c.jal or
    // a not-taken conditional (target computed in decode as pc+imm);
    // PRED_PHT = a conditional branch whose direction came from the gshare
    // PHT; PRED_RAS = a JALR return whose target came from the RAS.
    typedef enum logic [1:0] {
        PRED_NONE,
        PRED_DIRECT,
        PRED_PHT,
        PRED_RAS
    } pred_source_t;

    // System-op kind (OPC_SYSTEM funct3=0 + OPC_MISC_MEM fence/fence.i).
    // Rides the D/E register so execute can pick the trap-entry / return /
    // halt / nop behaviour. SYS_NONE = not a system op.
    typedef enum logic [3:0] {
        SYS_NONE,
        SYS_ECALL,
        SYS_EBREAK,
        SYS_MRET,
        SYS_WFI,
        SYS_FENCE,
        SYS_FENCE_I,
        SYS_SRET,        // S_MODE_EN only
        SYS_SFENCE_VMA   // S_MODE_EN only; a nop unless SV32_EN
    } sys_op_t;

    // mcause exception / interrupt codes (mcause[31]=1 -> interrupt).
    // XLEN-wide so they map 1:1 onto the mcause register.
    localparam logic [XLEN-1:0] MCAUSE_INSTR_ACC = 32'h0000_0001;  // instruction access fault
    localparam logic [XLEN-1:0] MCAUSE_ILLEGAL = 32'h0000_0002;  // illegal instruction
    localparam logic [XLEN-1:0] MCAUSE_BREAKPOINT = 32'h0000_0003;  // ebreak
    localparam logic [XLEN-1:0] MCAUSE_LAD_MIS = 32'h0000_0004;  // load addr misaligned
    localparam logic [XLEN-1:0] MCAUSE_LAD_ACC = 32'h0000_0005;  // load access fault
    localparam logic [XLEN-1:0] MCAUSE_SAD_MIS = 32'h0000_0006;  // store/AMO addr misaligned
    localparam logic [XLEN-1:0] MCAUSE_SAD_ACC = 32'h0000_0007;  // store/AMO access fault
    localparam logic [XLEN-1:0] MCAUSE_INSTR_PF = 32'h0000_000C;  // instruction page fault (12)
    localparam logic [XLEN-1:0] MCAUSE_LAD_PF = 32'h0000_000D;  // load page fault (13)
    localparam logic [XLEN-1:0] MCAUSE_SAD_PF = 32'h0000_000F;  // store/AMO page fault (15)
    localparam logic [XLEN-1:0] MCAUSE_ECALL_M = 32'h0000_000B;  // env call from M-mode (11)
    localparam logic [XLEN-1:0] MCAUSE_ECALL_U = 32'h0000_0008;  // env call from U-mode (8)
    localparam logic [XLEN-1:0] MCAUSE_ECALL_S = 32'h0000_0009;  // env call from S-mode (9)
    localparam logic [XLEN-1:0] MCAUSE_SSI = 32'h8000_0001;  // supervisor software interrupt
    localparam logic [XLEN-1:0] MCAUSE_STI = 32'h8000_0005;  // supervisor timer interrupt
    localparam logic [XLEN-1:0] MCAUSE_SEI = 32'h8000_0009;  // supervisor external interrupt
    localparam logic [XLEN-1:0] MCAUSE_MSI = 32'h8000_0003;  // machine software interrupt
    localparam logic [XLEN-1:0] MCAUSE_MTI = 32'h8000_0007;  // machine timer interrupt
    localparam logic [XLEN-1:0] MCAUSE_MEI = 32'h8000_000B;  // machine external interrupt

    // mstatus machine-mode field bit positions (RV32).
    localparam int MSTATUS_MIE_BIT = 3;  // M-mode global interrupt enable
    localparam int MSTATUS_MPIE_BIT = 7;  // prior MIE (saved on trap entry)
    localparam int MSTATUS_MPP_LO = 11;  // MPP[1:0]: 00=U, 01=S, 11=M
    localparam int MSTATUS_MPP_HI = 12;
    // Supervisor fields (S_MODE_EN).
    localparam int MSTATUS_SIE_BIT = 1;
    localparam int MSTATUS_SPIE_BIT = 5;
    localparam int MSTATUS_SPP_BIT = 8;
    localparam int MSTATUS_MPRV_BIT = 17;
    localparam int MSTATUS_SUM_BIT = 18;
    localparam int MSTATUS_MXR_BIT = 19;
    localparam int MSTATUS_TVM_BIT = 20;
    localparam int MSTATUS_TW_BIT = 21;
    localparam int MSTATUS_TSR_BIT = 22;
    // Writable mstatus bits: M + U (linux-soc) and M + S + U (S_MODE_EN).
    // Everything else (FS, VS, XS, SD, UBE/SBE/MBE) is read-only 0.
    localparam logic [XLEN-1:0] MSTATUS_WMASK_MU = 32'h0000_1888;
    localparam logic [XLEN-1:0] MSTATUS_WMASK_MSU = 32'h007E_19AA;
    // sstatus is a view of mstatus: SIE, SPIE, SPP, SUM, MXR.
    localparam logic [XLEN-1:0] SSTATUS_MASK = 32'h000C_0122;
    // Delegable exceptions: 0-9, 12, 13, 15 (ecall-from-M (11) and the
    // reserved 10/14 are read-only 0). Delegable interrupts: SSI, STI, SEI.
    localparam logic [XLEN-1:0] MEDELEG_MASK = 32'h0000_B3FF;
    localparam logic [XLEN-1:0] MIDELEG_MASK = 32'h0000_0222;
    // Software-writable mip bits from M (SSIP, STIP, SEIP) and from S via
    // sip (SSIP only). MSIP/MTIP/MEIP follow their sources.
    localparam logic [XLEN-1:0] MIP_WMASK_S = 32'h0000_0222;
    localparam logic [XLEN-1:0] SIP_WMASK = 32'h0000_0002;
    // Privilege encodings (priv[1:0], also the MPP encoding).
    localparam logic [1:0] PRIV_U = 2'b00;
    localparam logic [1:0] PRIV_S = 2'b01;
    localparam logic [1:0] PRIV_M = 2'b11;
    // linux-soc: M and U are implemented (no S), so MPP is WARL {00, 11}.
    // (On `main` only M exists and MPP is read-only 2'b11.)
    localparam logic [1:0] MSTATUS_MPP_M = 2'b11;
    localparam logic [1:0] MSTATUS_MPP_U = 2'b00;
    // mstatus reset value: MPP = M, everything else 0 (MIE=0, MPIE=0).
    localparam logic [XLEN-1:0] MSTATUS_RESET = 32'h0000_1800;

    // mtvec MODE field (mtvec[1:0]).
    localparam logic [1:0] MTVEC_VECTORED = 2'b01;


    typedef enum logic [11:0] {
        CSR_ADDR_MSTATUS    = 12'h300,
        CSR_ADDR_MISA       = 12'h301,
        CSR_ADDR_MIE        = 12'h304,
        CSR_ADDR_MTVEC      = 12'h305,
        CSR_ADDR_MSCRATCH   = 12'h340,
        CSR_ADDR_MEPC       = 12'h341,
        CSR_ADDR_MCAUSE     = 12'h342,
        CSR_ADDR_MTVAL      = 12'h343,
        CSR_ADDR_MIP        = 12'h344,
        CSR_ADDR_MCYCLE     = 12'hB00,
        CSR_ADDR_MINSTRET   = 12'hB02,
        // Upper halves of the 64-bit machine counters (RV32 only).
        CSR_ADDR_MCYCLEH    = 12'hB80,
        CSR_ADDR_MINSTRETH  = 12'hB82,
        // Zicntr unprivileged read-only shadows. cycle/instret mirror
        // mcycle/minstret; time mirrors the CLINT's mtime (clint_timer
        // mtime_o -> CPU mtime_i), not a counter of its own.
        CSR_ADDR_CYCLE      = 12'hC00,
        CSR_ADDR_TIME       = 12'hC01,
        CSR_ADDR_INSTRET    = 12'hC02,
        CSR_ADDR_CYCLEH     = 12'hC80,
        CSR_ADDR_TIMEH      = 12'hC81,
        CSR_ADDR_INSTRETH   = 12'hC82,
        // Supervisor (S_MODE_EN).
        CSR_ADDR_MEDELEG    = 12'h302,
        CSR_ADDR_MIDELEG    = 12'h303,
        CSR_ADDR_MCOUNTEREN = 12'h306,
        CSR_ADDR_SSTATUS    = 12'h100,
        CSR_ADDR_SIE        = 12'h104,
        CSR_ADDR_STVEC      = 12'h105,
        CSR_ADDR_SCOUNTEREN = 12'h106,
        CSR_ADDR_SSCRATCH   = 12'h140,
        CSR_ADDR_SEPC       = 12'h141,
        CSR_ADDR_SCAUSE     = 12'h142,
        CSR_ADDR_STVAL      = 12'h143,
        CSR_ADDR_SIP        = 12'h144,
        CSR_ADDR_SATP       = 12'h180
    } csr_addr_t;

    // D/E pipeline register: everything decode produces for a (future)
    // execute stage. Single-direction packed struct, legal as one port
    // (matches the mem_req_t / mem_rsp_t convention).
    typedef struct packed {
        logic valid;  // a decoded instr is held this cycle
        logic [XLEN-1:0] pc;  // instr PC (P for low/32-bit, P+2 for upper half)
        logic [XLEN-1:0] instr;  // 32-bit word decode treated (native or RVC-expanded)
        logic is_compressed;  // source was a 16-bit RVC instr
        // rs1_addr rides D/E because execute needs it to classify a JALR as a
        // RAS return (rs1 in {x1,x5}). There is deliberately NO rs2_addr: it
        // was carried until 2026-09-02 and read by nothing -- the regfile read
        // ports are driven by decode's own combinational rs1_addr_o/rs2_addr_o,
        // not from this struct -- so it was five dead flops per pipeline stage.
        // `make lint` (UNUSEDSIGNAL) is what surfaced it.
        logic [4:0] rs1_addr;
        logic [XLEN-1:0] rs1_data;  // operand captured at decode (async read)
        logic [XLEN-1:0] rs2_data;
        logic [XLEN-1:0] imm;  // sign-extended I/S/B/U/J immediate
        logic [4:0] rd;
        logic reg_write;  // write back to rd
        logic csr_wren;  // write back to CSR (Zicsr subset)
        csr_op_t csr_op;  // CSR access type (Zicsr subset)
        logic [11:0] csr_addr;  // CSR address (Zicsr subset)
        alu_op_t alu_op;
        alu_src_a_t alu_src_a;
        alu_src_b_t alu_src_b;
        logic mem_read;
        logic mem_write;
        mem_size_t mem_size;
        logic mem_unsigned;  // load zero-extend (LBU/LHU)
        logic [1:0] mem_shamt;  // Zilx index scale (0 unscaled, log2 size scaled)
        // A extension (2026-11-22). At most one of the three is set, and only
        // together with the mem_read / mem_write that describe the access:
        //   lr  : mem_read            -- a load that sets the reservation
        //   sc  : mem_write, rd write -- a store that may be skipped; rd = 0/1
        //   amo : mem_read+mem_write  -- load phase, then a store phase of
        //                                amo_funct5(old, rs2); rd = old
        logic is_lr;
        logic is_sc;
        logic is_amo;
        logic [4:0] amo_funct5;  // instr[31:27], selects the AMO operation
        wb_src_t wb_src;
        branch_t branch_type;
        sys_op_t sys_op;  // OPC_SYSTEM funct3=0 / fence ops
        logic exception;  // decode requests a sync trap now
        logic [XLEN-1:0] exception_cause;  // mcause for the sync trap
        logic [XLEN-1:0] exception_tval;  // mtval for the sync trap (illegal=instr, else 0)
        logic illegal;  // opcode/encoding not decoded this phase
        // Branch-prediction metadata (prediction-at-decode). pred_valid marks
        // a control-flow instr decode attempted to predict; pred_taken is the
        // speculated direction; pred_target is the taken target (valid when
        // pred_taken); pred_source attributes the hit; pred_pht_index is the
        // gshare index snapshot (pc[IDX_W:1]^ghr) taken at decode, carried so the
        // PHT update at resolve uses the history the branch was predicted with
        // (an older branch may have shifted the GHR in between). Execute
        // compares these against the resolved outcome -> mispredict.
        logic pred_valid;
        logic pred_taken;
        logic [XLEN-1:0] pred_target;
        // WRITE-ONLY, on purpose. No RTL and no C++ reads pred_source; it
        // exists so a VCD shows WHICH source predicted a branch (direct / PHT
        // / RAS) when a mispredict is being debugged, which the sim's
        // aggregate accuracy and RAS counters cannot attribute. `make lint`
        // reports it as unused every run -- that is expected, do not chase it.
        // Cost is two flops per pipeline stage; delete it if that ever matters.
        pred_source_t pred_source;
        logic [BP_PHT_IDX_W-1:0] pred_pht_index;
    } de_t;

endpackage

`resetall
