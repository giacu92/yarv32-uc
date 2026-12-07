# riscv-tests ISA suite

The official RISC-V ISA tests, built for this Harvard core and run under the
Verilator harness. Complements the in-house oracles (`make regress`): those
cover implementation corners, this checks the ISA against code nobody here
wrote.

## Setup and run

`riscv-tests/` is a git submodule pinned to the commit in `UPSTREAM.md`, and is
never edited (`make verify-upstream` checks it against `riscv-tests.sha256`):

```bash
git submodule update --init --recursive sim/sw/compliance/riscv-tests
make -C sim/sw/compliance RISCV_PREFIX=<riscv32 prefix>   # build every test
make -C sim/sw/compliance SUITES=rv32ui ...               # one suite; `make list` shows them
cd sim && make compliance                                 # run on sim_top
cd sim && make compliance VPARAMS="-GS_MODE_EN=1"         # also run rv32si
```

On the SoC (S + Sv32 by default, so rv32si runs there): `make -C sim/soc
compliance`, and `make -C sim/sw/compliance v` + `make -C sim/soc
compliance-v` for the rv32u* suites in upstream's `v` (Sv32, U-mode)
environment. The SoC keeps its own XFAIL list (`sim/soc/compliance.py`).

One test by hand:

```bash
cd sim && PROBE=0x2000 NO_VCD=1 MAX_CYC=100000 ./obj_dir/Vsim_top \
    +IINIT=sw/compliance/build/rv32ui-add/imem.hex \
    +DINIT=sw/compliance/build/rv32ui-add/dmem.hex
```

## Verdict

`env/link_harvard.ld` pins `tohost` at D-mem `0x2000` for every test, so one
`PROBE=0x2000` reads all of them. Upstream encoding:

| `tohost` | Meaning |
|---|---|
| `0x1` | pass |
| `2n+1` | failed test case `n` |
| `0x539` | trap with no handler |
| `0`, or no park | never reported (hang or `MAX_CYC`) |

The environment's handler parks in a one-instruction loop so the harness's
8-identical-retires park detection ends the run immediately.

## What is here

| Path | |
|---|---|
| `riscv-tests/` | upstream, untouched |
| `env/riscv_test.h`, `env/link_harvard.ld` | replacement `p` environment and Harvard linker script (`.text` → I-mem 0, `.tohost` + data → D-mem 0x2000) |
| `test.mk`, `test_v.mk` | per-test build over `sw/common/sw_build.mk` (`p` and `v` envs) |
| `Makefile` | suite discovery, `verify-upstream`, `v` |

Tests build with **no C extension** (`-march=rv32ima_zicsr_zifencei`), as
upstream does: with C on, the assembler would compress `add` into `c.add`.
`rv32uc` turns C on per case.

## Suites and expected failures

Built: `rv32ui`, `rv32um`, `rv32ua`, `rv32uc`, `rv32mi`, `rv32si` (run only
when the core has `S_MODE_EN=1`). Not runnable: F/D, bitmanip, packed SIMD.

Expected failures, listed in `COMPLIANCE_XFAIL` in `sim/Makefile` (an
unexpected pass, `XPASS`, also fails the run):

| Test | Why |
|---|---|
| `rv32ui-fence_i` | Harvard: the LSU cannot write the I-mem |
| `rv32ui-ma_data` | misaligned access traps (legal), the test expects it to complete |
| `rv32uc-rvc` | case 6 only: a data load from `.text` (I-mem) |
| `rv32mi-pmpaddr` | no PMP |
| `rv32mi-illegal` | S builds only: its handler loads the trapping word from I-mem |
| `rv32si-dirty` | S builds without `SV32_EN` only |
