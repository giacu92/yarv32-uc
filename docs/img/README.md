# docs/img

## yarv_core_overview (.svg / .png / .drawio)

This is an architecture overview of the yarv core as built in the Linux SoC (`src/rtl/soc/top_soc.sv`, defaults `SOC_S_MODE_EN = SOC_SV32_EN = 1`, `SOC_FE_OUT_REG = 1`, `CACHE_HIT_LAT2 = 3`). It shows:

- **Three pipeline stages as columns:** PC gen / fetch, decode, and execute + writeback. Thin bars between the columns are the F/D output registers (FE_OUT_REG) and the D/E register.
- **Blocks inside each stage**, with notes taken from the RTL headers and `rv32_pkg.sv`.
- **Paths between blocks:** redirect and flush paths (red, dashed) run back along the top. Predictor lookup and training paths are purple and dotted.
- **Sv32 MMU at the memory ports:** the ITLB, the DTLB, the page-table walker and the AXI4-Lite bridge.
- **SoC memory side:** `dport_32to64`, then `cache_cntrl` from the pinned `yarv32-native-caches` submodule (I/D caches, boot ROM, SDRAM controller), then the in-package SDRAM.
- **AXI4-Lite peripheral path:** the xbar, UART 16550, SPI (microSD), GPIO, CLINT and PLIC, plus the interrupt lines back to `mip`.

The MCU top (`top_module.sv`) uses the same core with 16 KiB BSRAM I-mem and D-mem instead of the caches, and has no MMU. The figure does not draw that build.

## Regenerating

All three files come from one script with one geometry:

```sh
python3 -m venv /tmp/venv && /tmp/venv/bin/pip install cairosvg   # once, for the PNG
/tmp/venv/bin/python docs/img/gen_overview.py
```

- The script writes `yarv_core_overview.svg`, a hand-laid SVG with fonts Liberation Sans / Arial / Helvetica.
- It writes `yarv_core_overview.drawio`, uncompressed mxGraph XML that opens in draw.io / diagrams.net for manual edits. It holds the same boxes and arrows, as free-standing edges with waypoints.
- If `cairosvg` imports, it also writes `yarv_core_overview.png` at 2000 x 1500 px. Without it the script skips the PNG.

To change the figure, edit the layout section of `gen_overview.py`, not the outputs. Edits made in draw.io are not carried back to the SVG or PNG. If a label is estimated to overflow its box, the script prints a warning on stderr.
