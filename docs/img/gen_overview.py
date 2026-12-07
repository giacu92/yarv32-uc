#!/usr/bin/env python3
"""Generate the yarv core + Linux SoC architecture overview.

One geometry, two outputs:
  yarv_core_overview.svg     hand-laid SVG (what the PNG is rendered from)
  yarv_core_overview.drawio  the same boxes/arrows as uncompressed mxGraph XML
and, if cairosvg is importable, yarv_core_overview.png (2000 px wide).

    python3 docs/img/gen_overview.py          # from the repo root
    pip install cairosvg                      # only needed for the PNG

Every label is taken from the RTL (src/rtl/core, src/rtl/pkg/rv32_pkg.sv,
src/rtl/soc/top_soc.sv, the cache submodule); see docs/img/README.md.
"""

import html
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
W, H = 2000, 1500
FONT = "Liberation Sans, Arial, Helvetica, sans-serif"

# Pastel column fills and their darker strokes.
C = {
    "fetch": ("#DCEBFA", "#4A78B0"),
    "decode": ("#DFF2DF", "#4C8C4A"),
    "exec": ("#FDE9D3", "#C07A2C"),
    "mmu": ("#EEE5F7", "#7E57A8"),
    "mem": ("#FFF5CC", "#B8962E"),
    "peri": ("#DFF1F1", "#3E8A8A"),
    "core": ("#FAFAFA", "#888888"),
}
ARROW = {
    "data": ("#333333", ""),
    "redir": ("#C62828", "7,4"),
    "train": ("#6A1B9A", "2,3"),
    "irq": ("#E07000", ""),
}

shapes = []  # (kind, dict)


def width_warn(text, size, bold, avail, where):
    est = len(text) * size * (0.56 if bold else 0.52)
    if est > avail:
        print(f"warn: '{text}' ~{est:.0f}px > {avail}px ({where})", file=sys.stderr)


def area(x, y, w, h, col, label=None, dashed=False, label_xy=None, label_size=13):
    shapes.append(("area", dict(x=x, y=y, w=w, h=h, col=col, label=label, dashed=dashed,
                                label_xy=label_xy, label_size=label_size)))


def column(x, y, w, h, col, title):
    shapes.append(("column", dict(x=x, y=y, w=w, h=h, col=col, title=title)))


def box(x, y, w, h, col, title, lines=(), size=12, tsize=13.5, fill="#FFFFFF", center=False):
    for t in lines:
        width_warn(t, size, False, w - 16, title)
    width_warn(title, tsize, True, w - 16, title)
    shapes.append(("box", dict(x=x, y=y, w=w, h=h, col=col, title=title, lines=list(lines),
                               size=size, tsize=tsize, fill=fill, center=center)))


def bar(x, y, w, h, label):
    shapes.append(("bar", dict(x=x, y=y, w=w, h=h, label=label)))


def slots(x, y, w, h, n, col):
    shapes.append(("slots", dict(x=x, y=y, w=w, h=h, n=n, col=col)))


def arrow(pts, kind="data", label=None, lxy=None, both=False, lanchor="start", head=True):
    shapes.append(("arrow", dict(pts=pts, kind=kind, label=label, lxy=lxy, both=both,
                                 lanchor=lanchor, head=head)))


def text(x, y, s, size=12, bold=False, color="#222222", anchor="start", italic=False, rot=False):
    shapes.append(("text", dict(x=x, y=y, s=s, size=size, bold=bold, color=color,
                                anchor=anchor, italic=italic, rot=rot)))


# ---------------------------------------------------------------- layout
text(30, 38, "yarv: RV32IMAC + Zicsr + Zifencei core (M / S / U, Sv32) in the Linux SoC",
     size=24, bold=True)
text(30, 62, "3-stage in-order single-issue pipeline, 50 MHz on a Gowin GW2AR-18C (Tang Nano 20K). "
     "Drawn from src/rtl/ for the SoC build: SOC_S_MODE_EN = SOC_SV32_EN = 1, SOC_FE_OUT_REG = 1, "
     "CACHE_HIT_LAT2 = 3.", size=13, color="#555555")

# CPU top frame
area(15, 78, 1970, 822, "core",
     label="rv32imac_zicsr_zifencei.sv (CPU top)", label_xy=(25, 96), label_size=12)

# Stage columns
column(30, 104, 472, 686, "fetch", "PC Gen / Fetch   (fetch_stage.sv)")
column(540, 104, 572, 686, "decode", "Decode   (decode_stage.sv)")
column(1150, 104, 805, 686, "exec", "Execute + Writeback   (execute_stage.sv, alu.sv)")

# Pipeline registers
bar(512, 170, 20, 605, "F/D: registered buffer head + head+1 (FE_OUT_REG)")
bar(1121, 170, 20, 605, "D/E register (de_t control word + operands)")

# --- Fetch
FX, FW = 100, 380
box(FX, 170, FW, 86, "fetch", "PC gen / next-PC mux",
    ["pc_q: next aligned 8-byte block, or redirect target",
     "priority: execute redirect > decode prediction",
     "target read launched in the redirect cycle"])
box(FX, 272, FW, 84, "fetch", "I-fetch request (64-bit, 2 outstanding)",
    ["aligned 8-byte reads, inflight_q = 0..2",
     "in-flight PC FIFO req_pc_q / req_pc2_q",
     "ready split by addr bit 23 (cached / uncached)"])
box(FX, 372, FW, 84, "fetch", "Response split + stale drop",
    ["64-bit word -> 1 or 2 PC-stamped 32-bit entries",
     "stale_q drops replies to killed reads; the new",
     "path is fetched without waiting for the drain"])
box(FX, 472, FW, 58, "fetch", "PHT lookup at push (BP_PUSH_LOOKUP)",
    ["direction bits + GHR snapshot ride in the entry"])
box(FX, 546, FW, 229, "fetch", "Instruction buffer",
    ["8 x 32-bit words: instr, PC, fault, prediction",
     "decode pops 1 word/cycle (2 on a target stitch)"])
slots(FX + 20, 610, FW - 40, 36, 8, "fetch")
text(FX + FW / 2, 666, "circular FIFO; head and head+1 copied into the F/D output flops",
     size=11, color="#555555", anchor="middle", italic=True)
text(FX + 10, 700, "redirect: count = 0, every in-flight read", size=12)
text(FX + 10, 716, "marked stale; never on the buffer write path", size=12)
text(FX + 10, 744, "64-bit fetch delivers 2 words (3-4 with RVC)", size=12)

# --- Decode
DX, DW = 562, 530
area(DX, 170, DW, 196, "decode", label=None)
shapes[-1][1]["fill_override"] = "#FFFFFF"
text(DX + 10, 189, "Branch prediction at decode   (branch_predictor.sv)", size=13.5, bold=True)
box(DX + 12, 200, 250, 46, "decode", "gshare PHT 512 x 2-bit", ["index pc ^ GHR"], size=11.5,
    tsize=12.5)
box(DX + 268, 200, 250, 46, "decode", "GHR 9-bit", ["shifted at resolve"], size=11.5, tsize=12.5)
box(DX + 12, 254, 250, 46, "decode", "RAS 8 x 32-bit", ["return targets (x1 / x5)"], size=11.5,
    tsize=12.5)
box(DX + 268, 254, 250, 46, "decode", "Direct target  pc + imm", ["JAL / c.j / branches, no BTB"],
    size=11.5, tsize=12.5)
text(DX + 10, 322, "predicted taken -> redirect fetch, flush RVC hold buffer", size=12)
text(DX + 10, 338, "lookup uses PC + GHR only (off the regfile path)", size=12)
text(DX + 10, 354, "trained only at resolve: no wrong-path pollution", size=12)

box(DX, 386, 250, 80, "decode", "Register file (reg_file.sv)",
    ["32 x 32-bit, x0 = 0", "2 async reads / 1 write", "BSRAM (ram_style block)"])
box(DX + 280, 386, 250, 80, "decode", "Operand forwarding",
    ["distance-1 execute -> decode", "bypass into D/E: RAW, load-use", "and DIV results, 0 bubbles"])
box(DX, 492, DW, 98, "decode", "Decoder (expand-then-decode)",
    ["RV32I M A C, Zicsr, Zifencei, ecall / ebreak / mret / sret / wfi",
     "sfence.vma (S): flush TLBs + refetch",
     "illegal: unknown op, CSR not implemented / read-only / privilege",
     "builds de_t (ALU op, operand selects, mem / CSR / sys op, pred_*)"])
box(DX, 606, DW, 90, "decode", "RVC expander + hold buffer",
    ["c_expand: 16-bit -> 32-bit equivalent, then the same decoder",
     "upper half of a word held and decoded next cycle (PC + 2)",
     "32-bit instr across words: target span 0 bubbles, sequential 1"])
box(DX, 712, DW, 63, "decode", "Stall / flush",
    ["stall_o back-pressures fetch on execute's stall or a hold collision",
     "flushed by execute redirect; predicted redirect flushes the hold"], size=11.5)

# --- Execute
LX, LW = 1170, 368
RX, RW = 1566, 376
box(LX, 170, LW, 100, "exec", "Branch resolver + redirect (golden)",
    ["resolves every branch / jump in execute",
     "mispredict vs carried pred_* -> redirect",
     "also trap / xret / fence.i / sfence.vma; flush F/D, D/E",
     "trains PHT / GHR / RAS at resolve"])
box(LX, 286, LW, 46, "exec", "Operand select",
    ["rs1 / rs2 / pc / imm / pc+4 (fwd already applied)"], size=11.5)
area(LX, 348, LW, 214, "exec", label=None)
shapes[-1][1]["fill_override"] = "#FFFFFF"
text(LX + 10, 367, "ALU (alu.sv)", size=13.5, bold=True)
box(LX + 12, 376, LW - 24, 42, "exec", "ADD / SUB, logic, shifts, compare",
    ["single cycle; ea_o adder tap feeds the LSU"], size=11.5, tsize=12.5)
box(LX + 12, 426, LW - 24, 42, "exec", "MUL / MULH / MULHSU / MULHU",
    ["single cycle on the DSP (MUL_SHARED_DSP)"], size=11.5, tsize=12.5)
box(LX + 12, 476, LW - 24, 42, "exec", "DIV / DIVU / REM / REMU",
    ["restoring, 32 iterations (EX_DIV_BUSY stall)"], size=11.5, tsize=12.5)
text(LX + 10, 540, "start / result_valid handshake for the divider", size=12)
text(LX + 10, 555, "0 or 1 result per cycle: in-order, single-issue", size=12)
box(LX, 580, LW, 84, "exec", "Writeback mux -> regfile write port",
    ["ALU / PC+4 / load data / CSR old value /",
     "AMO old value / SC result",
     "same value forwarded to decode (0 bubbles)"])
box(LX, 680, LW, 95, "exec", "Unified execute FSM",
    ["IDLE, MEM_LAUNCH, MEM_WAIT, MEM_TRAP,",
     "DIV_BUSY, CSR_WAIT, FENCEI",
     "multi-cycle ops stall decode and fetch",
     "pending interrupt never preempts a mem op"])

box(RX, 170, RW, 140, "exec", "CSR regfile (csr_regfile.sv)",
    ["M + S + U: mstatus, misa, mie / mip, mtvec,",
     "mepc, mcause, mtval, mscratch, medeleg / mideleg",
     "S: sstatus, sie / sip, stvec, sepc, scause, satp",
     "mcycle(h), minstret(h); cycle / time / instret",
     "time = CLINT mtime; registered read (CSR_WAIT)",
     "(m / s)counteren, TVM / TSR / TW, MPRV / SUM / MXR"], size=11.5)
box(RX, 326, RW, 112, "exec", "Trap unit (trap_unit.sv)",
    ["sync exceptions, interrupt entry, mret / sret",
     "M level: MEI > MSI > MTI (not delegated)",
     "S level: SEI > SSI > STI (mideleg)",
     "exceptions to S via medeleg (from S or U)",
     "WFI wakes on mip & mie, ignoring MIE"], size=11.5)
box(RX, 454, RW, 321, "exec", "LSU (load / store unit)",
    ["aligned D-mem load launched live from the",
     "ALU EA (LSU_LIVE_LOAD); stores and peri ops",
     "go through a capture state; stores are posted",
     "",
     "misaligned access -> address-misaligned trap",
     "sub-word select / sign-extend on mem_addr_q[1:0]",
     "",
     "A: LR / SC reservation {valid, word addr};",
     "AMO = load -> AMO ALU (swap/add/xor/and/or/",
     "min/max[u]) -> store, old value to rd",
     "",
     "steer on addr[28]: 0 -> D-mem port, 1 -> peri",
     "Sv32 on: every access from the captured launch",
     "MMU faults -> page / access fault traps"], size=11.5)

# --- MMU band (inside the CPU top)
area(30, 800, 1690, 95, "mmu", label="mmu.sv   Sv32 translation at the memory ports (SV32_EN = 1 on the SoC;"
     " plain wires when translation is off)", dashed=True, label_xy=(500, 816), label_size=12)
box(45, 824, 437, 62, "mmu", "ITLB: 4 entries, fully assoc., round-robin",
    ["1-entry request stage; faults returned in order"], size=11.5, tsize=12.5)
box(690, 824, 440, 62, "mmu", "Page-table walker (2-level Sv32)",
    ["walks through the D port; Svade (HW never sets A/D)",
     "4 KiB + 4 MiB pages, no ASID, flush on sfence.vma / satp"], size=11.5, tsize=12.5)
box(1280, 824, 425, 62, "mmu", "DTLB: 4 entries, fully assoc., round-robin",
    ["registered lookup + 1-entry out buffer; PA bit 28"], size=11.5, tsize=12.5)
box(1733, 818, 222, 70, "core", "AXI4-Lite master bridge",
    ["axi4_lite_master_bridge", "native -> AXI4-Lite, 1 outst."], size=11.5, tsize=12.5)

# --- Memory system (top_soc + cache submodule)
box(1040, 915, 250, 50, "mem", "dport_32to64 (top_soc)", ["32-bit LSU port -> 64-bit D-port"],
    size=11.5, tsize=12.5)
area(15, 982, 1340, 300, "mem",
     label="cache_cntrl   (src/sub/yarv32-native-caches, pinned submodule)",
     label_xy=(460, 1001), label_size=13)
box(35, 1016, 410, 112, "mem", "I-cache",
    ["16 KiB, 2-way, 32 B lines, 64-bit read port",
     "up to 2 outstanding reads (fetch buffer)",
     "hit: 2 cycles if the line table vouches",
     "for the line, else 3 (HIT_LAT2[0])"])
box(465, 1016, 245, 112, "mem", "Boot ROM 2 KiB",
    ["@ 0x80_0000, reset vector", "M9 loader (UART / SD)", "ctrl reg @ 0x80_1000:",
     "cache bypass bit"])
box(730, 1016, 610, 112, "mem", "D-cache",
    ["16 KiB, 2-way, 32 B lines, 64-bit port; write-back, write-allocate",
     "hit: 2 cycles if the line table vouches for the line, else 3 (HIT_LAT2[1])",
     "fence.i (EX_FENCEI handshake): write back dirty D lines, invalidate I",
     "addr bit 23 = 0: SDRAM (cacheable), 1: boot ROM / ctrl reg"])
box(35, 1146, 1305, 48, "mem", "Miss / refill / write-back control + port arbitration",
    ["32 B line refills and dirty-victim write-backs, per-set round-robin victim, "
     "I and D ports share one SDRAM channel"])
box(35, 1220, 1305, 48, "mem", "sdram_controller",
    ["burst host interface, auto-refresh spaced for CLK_FREQ_MHZ = 50, 200 us power-up wait"])
box(420, 1310, 520, 58, "mem", "SDRAM 8 MiB (in-package GW2AR die)",
    ["32-bit, O_sdram_* / IO_sdram_dq, clock = 50 MHz shifted 180 deg (rPLL CLKOUTP)"],
    fill="#FFF9E0")

# --- Peripherals
area(1380, 905, 575, 470, "peri", label="top_soc peripherals (AXI4-Lite, map in rv32_pkg)",
     label_xy=(1395, 924), label_size=13)
box(1395, 936, 545, 50, "peri", "axi4_lite_xbar  1 -> 5",
    ["0x1xxx_xxxx window; unmapped address -> DECERR"], size=11.5)
PY = [1006, 1064, 1122, 1180, 1238]
PB = [
    ("UART 16550 (ns16550a)  0x1000_0000", "console, 115200 Bd, reg-shift 2, irq -> PLIC src 1"),
    ("SPI master  0x1000_6000", "microSD in SPI mode (boot medium), irq -> PLIC src 3"),
    ("GPIO  0x1000_7000", "4 pins, per-bit tri-state, irq -> PLIC src 4"),
    ("CLINT (SiFive layout)  0x1001_0000", "msip +0, mtimecmp +0x4000, mtime +0xBFF8"),
    ("PLIC (SiFive)  0x1040_0000", "context 0 -> MEIP, context 1 -> SEIP"),
]
for y, (t, l) in zip(PY, PB):
    box(1440, y, 470, 48, "peri", t, [l], size=11.5, tsize=12.5)

# Legend
LGX, LGY = 30, 1405
area(15, 1390, 1340, 98, "core", label=None)
text(LGX, LGY + 14, "Legend", size=13, bold=True)
lg = [("data", "data / request path"), ("redir", "redirect / flush"),
      ("train", "predictor lookup / training"), ("irq", "interrupt lines")]
x0 = LGX + 80
for k, s in lg:
    arrow([(x0, LGY + 10), (x0 + 50, LGY + 10)], k)
    text(x0 + 58, LGY + 14, s, size=12)
    x0 += 250
bar(x0 + 5, LGY - 2, 12, 26, "")
text(x0 + 25, LGY + 14, "pipeline register", size=12)
text(LGX, LGY + 44, "Writeback happens in Execute: there is no separate commit stage. "
     "Loads, DIV/REM, CSR reads, AMOs and fence.i hold the pipe in the execute FSM.", size=12)
text(LGX, LGY + 62, "MMU, AXI bridge and caches are shown for the SoC build; the MCU top "
     "(top_module.sv) replaces the caches with 16 KiB BSRAM I-mem / D-mem and has no MMU.", size=12)
text(LGX, LGY + 80, "Peripherals not drawn: the MCU-era I2C / FFT / I2S blocks exist as "
     "source but no top on this branch instantiates them.", size=12)

# ---------------------------------------------------------------- arrows
# Fetch internal
arrow([(FX, 314), (58, 314), (58, 824)])
text(51, 600, "64-bit fetch request (VA)", size=11, color="#333333", anchor="middle", rot=True)
arrow([(80, 824), (80, 414), (FX, 414)], label=None)
text(94, 650, "fetch response (64-bit)", size=11, color="#333333", anchor="middle", rot=True)
arrow([(290, 356), (290, 372)])  # request -> response bookkeeping (in-flight PC)
arrow([(290, 456), (290, 472)])
arrow([(290, 530), (290, 546)])
arrow([(290, 256), (290, 272)])
# fetch buffer -> F/D -> RVC
arrow([(FX + FW, 628), (512, 628)])
arrow([(532, 651), (DX, 651)], label="instr, pc", lxy=(DX - 2, 644), lanchor="end")
# push-time PHT read: fetch -> predictor PHT
arrow([(FX + FW, 500), (548, 500), (548, 223), (DX + 12, 223)], "train", both=True)
# decode internal
arrow([(820, 606), (820, 590)])            # RVC -> decoder
arrow([(650, 492), (650, 466)], label="rs1 / rs2", lxy=(644, 488), lanchor="end")  # decoder -> RF
arrow([(812, 426), (842, 426)])            # RF -> fwd
arrow([(DX + DW, 426), (1121, 426)], label="operands", lxy=(1096, 418), lanchor="end")
arrow([(DX + DW, 545), (1121, 545)], label="de_t", lxy=(1100, 538), lanchor="end")
arrow([(DX + DW, 512), (1104, 512), (1104, 330), (DX + DW, 330)])   # decoder -> predictor
# D/E -> execute
arrow([(1141, 309), (LX, 309)])
arrow([(1141, 220), (LX, 220)], label="pred_*", lxy=(1146, 212))
# execute internal
arrow([(1354, 270), (1354, 286)])
arrow([(1354, 332), (1354, 348)])
arrow([(1354, 562), (1354, 580)])
arrow([(LX + LW, 485), (RX, 485)])           # ALU ea_o -> LSU
text(LX + LW + 3, 479, "EA", size=11)
arrow([(RX, 620), (LX + LW, 620)], label="load", lxy=(LX + LW + 3, 614))
arrow([(1752, 310), (1752, 326)], both=True)  # CSR <-> trap
arrow([(RX, 290), (1552, 290), (1552, 600), (LX + LW, 600)])   # CSR old -> WB
arrow([(RX, 360), (1558, 360), (1558, 250), (LX + LW, 250)], "redir")  # trap target -> redirect
text(1546, 246, "trap target", size=11, color="#C62828", anchor="end")
# writeback to regfile + forward
arrow([(LX, 640), (1156, 640), (1156, 478), (DX + 125, 478), (DX + 125, 466)])
arrow([(DX + 405, 478), (DX + 405, 466)])
text(985, 474, "writeback rd / data", size=11)
# training
arrow([(LX, 255), (DX + DW, 255)], "train", label="train", lxy=(1096, 250), lanchor="end")
# redirects along the top channel
arrow([(1250, 170), (1250, 146), (240, 146), (240, 170)], "redir",
      label="execute redirect (mispredict, trap, xret, fence.i, sfence.vma)",
      lxy=(1240, 162), lanchor="end")
arrow([(700, 170), (700, 158), (330, 158), (330, 170)], "redir",
      label="predicted redirect (decode)", lxy=(345, 168))
# LSU -> DTLB -> dport / bridge
arrow([(1752, 775), (1752, 795), (1600, 795), (1600, 824)], label="D req (VA)", lxy=(1606, 815))
arrow([(1705, 852), (1733, 852)])
arrow([(1844, 888), (1844, 936)], label="AXI4-Lite", lxy=(1850, 916))
arrow([(1330, 886), (1330, 940), (1290, 940)], label="D req (PA)", lxy=(1336, 908))
arrow([(1165, 965), (1165, 1016)], both=True)
arrow([(1280, 852), (1130, 852)], "train", both=True)
arrow([(482, 852), (690, 852)], "train", both=True)
text(586, 845, "walk", size=11, color="#6A1B9A", anchor="middle")
text(1205, 845, "walk", size=11, color="#6A1B9A", anchor="middle")
# ITLB -> I-cache
arrow([(250, 886), (250, 1016)], label="PA", lxy=(256, 960))
arrow([(80, 1016), (80, 886)])
# caches -> control -> sdram
arrow([(240, 1128), (240, 1146)], both=True)
arrow([(587, 1128), (587, 1146)], both=True)
arrow([(1035, 1128), (1035, 1146)], both=True)
arrow([(680, 1194), (680, 1220)], both=True)
arrow([(680, 1268), (680, 1310)], both=True)
# xbar -> peripherals
arrow([(1417, 986), (1417, 1262)], label=None)
for y in PY:
    arrow([(1417, y + 24), (1440, y + 24)])
# interrupts
arrow([(1910, 1204), (1968, 1204), (1968, 240), (RX + RW, 240)], "irq")
arrow([(1910, 1268), (1968, 1268), (1968, 1204)], "irq", head=False)
arrow([(1910, 1030), (1925, 1030), (1925, 1250), (1910, 1250)], "irq")
arrow([(1910, 1088), (1925, 1088)], "irq", head=False)
arrow([(1910, 1146), (1925, 1146)], "irq", head=False)
text(1981, 760, "msip, mtip, mtime (CLINT)  +  meip, seip (PLIC)  ->  mip",
     size=11, color="#E07000", anchor="middle", rot=True)


# ---------------------------------------------------------------- SVG
def esc(s):
    return html.escape(s, quote=True)


def svg():
    o = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" '
         f'viewBox="0 0 {W} {H}" font-family="{FONT}">',
         "<defs>"]
    for k, (col, _) in ARROW.items():
        o.append(f'<marker id="ah-{k}" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" '
                 f'markerHeight="7" orient="auto-start-reverse"><path d="M0,0 L10,5 L0,10 z" '
                 f'fill="{col}"/></marker>')
    o.append("</defs>")
    o.append(f'<rect width="{W}" height="{H}" fill="#FFFFFF"/>')
    for kind, d in shapes:
        if kind == "area":
            fill, stroke = C[d["col"]]
            fill = d.get("fill_override", fill)
            dash = ' stroke-dasharray="8,4"' if d["dashed"] else ""
            o.append(f'<rect x="{d["x"]}" y="{d["y"]}" width="{d["w"]}" height="{d["h"]}" rx="10" '
                     f'fill="{fill}" stroke="{stroke}" stroke-width="1.5"{dash}/>')
            if d["label"]:
                lx, ly = d["label_xy"]
                o.append(f'<text x="{lx}" y="{ly}" font-size="{d["label_size"]}" font-weight="bold" '
                         f'fill="{stroke}">{esc(d["label"])}</text>')
        elif kind == "column":
            fill, stroke = C[d["col"]]
            o.append(f'<rect x="{d["x"]}" y="{d["y"]}" width="{d["w"]}" height="{d["h"]}" rx="8" '
                     f'fill="{fill}" stroke="{stroke}" stroke-width="1.5"/>')
            o.append(f'<rect x="{d["x"]}" y="{d["y"]}" width="{d["w"]}" height="32" rx="8" '
                     f'fill="{stroke}"/>')
            o.append(f'<text x="{d["x"] + d["w"] / 2}" y="{d["y"] + 22}" font-size="16" '
                     f'font-weight="bold" fill="#FFFFFF" text-anchor="middle">{esc(d["title"])}</text>')
        elif kind == "box":
            _, stroke = C[d["col"]]
            o.append(f'<rect x="{d["x"]}" y="{d["y"]}" width="{d["w"]}" height="{d["h"]}" rx="7" '
                     f'fill="{d["fill"]}" stroke="{stroke}" stroke-width="1.4"/>')
            ty = d["y"] + d["tsize"] + 4
            o.append(f'<text x="{d["x"] + 8}" y="{ty}" font-size="{d["tsize"]}" font-weight="bold" '
                     f'fill="#1A1A1A">{esc(d["title"])}</text>')
            ly = ty + d["size"] + 4
            for ln in d["lines"]:
                if ln:
                    o.append(f'<text x="{d["x"] + 8}" y="{ly}" font-size="{d["size"]}" '
                             f'fill="#333333">{esc(ln)}</text>')
                ly += d["size"] + (4 if ln else -2)
        elif kind == "bar":
            o.append(f'<rect x="{d["x"]}" y="{d["y"]}" width="{d["w"]}" height="{d["h"]}" rx="3" '
                     f'fill="#6B6B6B"/>')
            if d["label"]:
                cx, cy = d["x"] + d["w"] / 2 + 4, d["y"] + d["h"] / 2
                o.append(f'<text x="{cx}" y="{cy}" font-size="11.5" fill="#FFFFFF" '
                         f'text-anchor="middle" transform="rotate(-90 {cx} {cy})">'
                         f'{esc(d["label"])}</text>')
        elif kind == "slots":
            _, stroke = C[d["col"]]
            sw = d["w"] / d["n"]
            for i in range(d["n"]):
                f = "#F2F7FD"
                o.append(f'<rect x="{d["x"] + i * sw:.1f}" y="{d["y"]}" width="{sw:.1f}" '
                         f'height="{d["h"]}" fill="{f}" stroke="{stroke}" stroke-width="1"/>')
                o.append(f'<text x="{d["x"] + i * sw + sw / 2:.1f}" y="{d["y"] + d["h"] / 2 + 4}" '
                         f'font-size="11" text-anchor="middle" fill="#333333">{i}</text>')
        elif kind == "arrow":
            col, dash = ARROW[d["kind"]]
            pts = " ".join(f"{x},{y}" for x, y in d["pts"])
            da = f' stroke-dasharray="{dash}"' if dash else ""
            ms = f' marker-start="url(#ah-{d["kind"]})"' if d["both"] else ""
            me = f' marker-end="url(#ah-{d["kind"]})"' if d["head"] else ""
            o.append(f'<polyline points="{pts}" fill="none" stroke="{col}" stroke-width="1.8"{da}'
                     f'{ms}{me}/>')
            if d["label"]:
                lx, ly = d["lxy"]
                o.append(f'<text x="{lx}" y="{ly}" font-size="11" fill="{col}" '
                         f'text-anchor="{d["lanchor"]}">{esc(d["label"])}</text>')
        elif kind == "text":
            if not d["s"]:
                continue
            fw = ' font-weight="bold"' if d["bold"] else ""
            fs = ' font-style="italic"' if d["italic"] else ""
            tr = f' transform="rotate(-90 {d["x"]} {d["y"]})"' if d["rot"] else ""
            o.append(f'<text x="{d["x"]}" y="{d["y"]}" font-size="{d["size"]}"{fw}{fs} '
                     f'fill="{d["color"]}" text-anchor="{d["anchor"]}"{tr}>{esc(d["s"])}</text>')
    o.append("</svg>")
    return "\n".join(o) + "\n"


# ---------------------------------------------------------------- draw.io
def drawio():
    cells = []
    n = [2]

    def nid():
        n[0] += 1
        return f"c{n[0]}"

    def vertex(value, style, x, y, w, h):
        cells.append(f'<mxCell id="{nid()}" value="{esc(value)}" style="{style}" vertex="1" '
                     f'parent="1"><mxGeometry x="{x}" y="{y}" width="{w}" height="{h}" '
                     f'as="geometry"/></mxCell>')

    def tstyle(size, color="#222222", bold=False, italic=False, align="left"):
        fs = (1 if bold else 0) | (2 if italic else 0)
        return (f"text;html=1;align={align};verticalAlign=middle;whiteSpace=nowrap;"
                f"fontFamily=Helvetica;fontSize={size};fontColor={color};fontStyle={fs};")

    def textcell(x, y, s, size, color="#222222", bold=False, italic=False, anchor="start",
                 rot=False):
        w = len(s) * size * 0.56 + 10
        h = size + 8
        if rot:
            # rotated label: a tall narrow cell centred on the anchor point
            vertex(s, tstyle(size, color, bold, italic, "center") + "horizontal=0;",
                   x - h + 3, y - w / 2, h, w)
            return
        if anchor == "middle":
            x -= w / 2
        elif anchor == "end":
            x -= w
        al = {"start": "left", "middle": "center", "end": "right"}[anchor]
        vertex(s, tstyle(size, color, bold, italic, al), x, y - size - 1, w, h)

    for kind, d in shapes:
        if kind == "area":
            fill, stroke = C[d["col"]]
            fill = d.get("fill_override", fill)
            dash = "dashed=1;dashPattern=8 4;" if d["dashed"] else ""
            vertex("", f"rounded=1;arcSize=2;whiteSpace=wrap;html=1;fillColor={fill};"
                       f"strokeColor={stroke};strokeWidth=1.5;{dash}",
                   d["x"], d["y"], d["w"], d["h"])
            if d["label"]:
                lx, ly = d["label_xy"]
                textcell(lx, ly, d["label"], d["label_size"], stroke, bold=True)
        elif kind == "column":
            fill, stroke = C[d["col"]]
            vertex("", f"rounded=1;arcSize=2;html=1;fillColor={fill};strokeColor={stroke};"
                       f"strokeWidth=1.5;", d["x"], d["y"], d["w"], d["h"])
            vertex(d["title"], f"rounded=1;arcSize=20;html=1;fillColor={stroke};strokeColor=none;"
                               f"fontColor=#FFFFFF;fontStyle=1;fontSize=16;fontFamily=Helvetica;",
                   d["x"], d["y"], d["w"], 32)
        elif kind == "box":
            _, stroke = C[d["col"]]
            body = "<br>".join(esc(ln) if ln else "&nbsp;" for ln in d["lines"])
            lab = (f'<b><font style="font-size:{d["tsize"]}px">{esc(d["title"])}</font></b>'
                   + (f'<br><font style="font-size:{d["size"]}px">{body}</font>' if body else ""))
            vertex(lab, f"rounded=1;arcSize=8;whiteSpace=wrap;html=1;fillColor={d['fill']};"
                        f"strokeColor={stroke};strokeWidth=1.4;align=left;verticalAlign=top;"
                        f"spacingLeft=6;spacingTop=0;fontFamily=Helvetica;fontColor=#1A1A1A;",
                   d["x"], d["y"], d["w"], d["h"])
        elif kind == "bar":
            vertex(d["label"], "rounded=1;html=1;fillColor=#6B6B6B;strokeColor=none;"
                               "fontColor=#FFFFFF;fontSize=11;horizontal=0;fontFamily=Helvetica;",
                   d["x"], d["y"], d["w"], d["h"])
        elif kind == "slots":
            _, stroke = C[d["col"]]
            sw = d["w"] / d["n"]
            for i in range(d["n"]):
                f = "#F2F7FD"
                vertex(str(i), f"rounded=0;html=1;fillColor={f};strokeColor={stroke};fontSize=11;",
                       round(d["x"] + i * sw, 1), d["y"], round(sw, 1), d["h"])
        elif kind == "arrow":
            col, dash = ARROW[d["kind"]]
            (sx, sy), (tx, ty) = d["pts"][0], d["pts"][-1]
            mids = "".join(f'<mxPoint x="{x}" y="{y}"/>' for x, y in d["pts"][1:-1])
            ds = f"dashed=1;dashPattern={dash.replace(',', ' ')};" if dash else ""
            st = "startArrow=block;startFill=1;startSize=5;" if d["both"] else "startArrow=none;"
            en = "endArrow=block;endFill=1;endSize=5;" if d["head"] else "endArrow=none;"
            style = (f"edgeStyle=none;html=1;rounded=0;{en}{st}"
                     f"strokeColor={col};strokeWidth=1.8;{ds}")
            cells.append(f'<mxCell id="{nid()}" value="" style="{style}" edge="1" parent="1">'
                         f'<mxGeometry relative="1" as="geometry">'
                         f'<mxPoint x="{sx}" y="{sy}" as="sourcePoint"/>'
                         f'<mxPoint x="{tx}" y="{ty}" as="targetPoint"/>'
                         + (f'<Array as="points">{mids}</Array>' if mids else "")
                         + "</mxGeometry></mxCell>")
            if d["label"]:
                lx, ly = d["lxy"]
                textcell(lx, ly, d["label"], 11, col, anchor=d["lanchor"])
        elif kind == "text":
            if d["s"]:
                textcell(d["x"], d["y"], d["s"], d["size"], d["color"], d["bold"], d["italic"],
                         d["anchor"], d["rot"])
    body = "\n        ".join(cells)
    return f"""<mxfile host="gen_overview.py" type="device">
  <diagram id="yarv-overview" name="yarv core overview">
    <mxGraphModel dx="{W}" dy="{H}" grid="0" gridSize="10" guides="1" tooltips="1" connect="1" arrows="1" fold="1" page="1" pageScale="1" pageWidth="{W}" pageHeight="{H}" math="0" shadow="0">
      <root>
        <mxCell id="0"/>
        <mxCell id="1" parent="0"/>
        {body}
      </root>
    </mxGraphModel>
  </diagram>
</mxfile>
"""


def main():
    s = svg()
    with open(os.path.join(HERE, "yarv_core_overview.svg"), "w") as f:
        f.write(s)
    with open(os.path.join(HERE, "yarv_core_overview.drawio"), "w") as f:
        f.write(drawio())
    try:
        import cairosvg
    except ImportError:
        print("cairosvg not installed: SVG and .drawio written, PNG skipped", file=sys.stderr)
        return
    cairosvg.svg2png(bytestring=s.encode(), write_to=os.path.join(HERE, "yarv_core_overview.png"),
                     output_width=W, output_height=H)


if __name__ == "__main__":
    main()
