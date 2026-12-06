# Firmware libraries (`sim/sw/common`)

Header-only C drivers for the core's peripherals and a few external devices.
Everything is `static`; include from any firmware built with `sw_build.mk`
(the `-I` is already set).

Conventions:

- **Polling by default.** Every wait is a busy loop. Interrupt plumbing exists
  but nothing is armed unless you call an `*_irq_enable`-style function.
- **Freestanding.** No malloc, no libc, no libgcc (`bmp280.h` carries its own
  64-bit arithmetic).
- **50 MHz core clock** is assumed by every `*_hz()` init; override with
  `-DXXX_CORE_HZ=...` (`TIMER_CORE_HZ`, etc.).
- **`sys.h` (and so `plic.h`) belongs in exactly one translation unit** — it
  defines the ISR table and the mtvec entry.

| Peripheral | Base | Header | On this branch's `sim_top` |
|---|---|---|---|
| UART (16550) | `0x1000_0000` | `uart.h` | yes |
| I2C | `0x1000_5000` | `i2c.h` | no (block not in the current tops) |
| SPI | `0x1000_6000` | `spi.h` | yes (MISO = MOSI) |
| GPIO | `0x1000_7000` | `gpio.h` | yes (pins looped back) |
| FFT | `0x1000_A000` | `fft.h` | no (block not in the current tops) |
| I2S | `0x1000_C000` | `i2s.h` | no (block not in the current tops) |
| CLINT | `0x1001_0000` | `timer.h` | yes |
| PLIC (SiFive) | `0x1040_0000` | `plic.h` | yes |

Device drivers on top: `w25q.h`, `mcp3208.h` (SPI); `ssd1306.h`,
`ssd1306_text.h`, `ds3231.h`, `bmp280.h` (I2C). None of the devices is
modelled in the sim (the I2C slave model went with the I2C block, which the current tops do not instantiate).

## Core

### `uart.h` — console

| Function | |
|---|---|
| `uart_putc(c)`, `uart_puts(s)` | blocking on `LSR.THRE` |
| `uart_getc()` | blocking on `LSR.DR` |
| `uart_put_hex32(v)` | prints `0x0000600D` |

No init: the 16550's divisor resets to 115200 at 50 MHz. Registers are
`UART_RBR`/`THR`/`IER`/`IIR`/`FCR`/`LCR`/`MCR`/`LSR`/`MSR`/`SCR` at
`UART_BASE + 4*i`. `-DUART_TX_PACED=1` replaces the TX poll with a delay
longer than a frame (board diagnostic: "FIFO full" vs "poll never returned").

### `sys.h` — CSRs and trap dispatch

| Function | |
|---|---|
| `sys_mstatus()`, `sys_mie()`, `sys_mip()`, `sys_mcause()`, `sys_mepc()`, `sys_mtval()`, `sys_mtvec()` | CSR reads |
| `sys_irq_global_enable/disable()` | `mstatus.MIE` |
| `sys_irq_source_enable/disable(mask)` | `mie` bits: `SYS_MIE_MEIE`/`MTIE`/`MSIE` |
| `sys_isr_install()` | point `mtvec` (direct) at the dispatcher; call once first |
| `sys_interrupt_attach/detach(code, fn)` | handler per cause: `SYS_MCAUSE_MEI`/`MTI`/`MSI` |
| `sys_isr_set_unhandled(fn)` | hook for any trap without a handler |
| `sys_cause_is_interrupt(mc)`, `sys_cause_code(mc)` | decode `mcause` |
| `sys_cycle()`, `sys_instret()` | low 32 bits (~86 s wrap at 50 MHz) |
| `sys_wfi()` | sleep until an enabled interrupt is pending |

Handlers are plain C functions; the entry carries the `interrupt("machine")`
attribute. Without a handler or hook, an unexpected interrupt masks `MIE` and
returns (fires once); an unhandled synchronous trap re-faults. CSR reads are
registered: a read reflects the previous cycle.

### `timer.h` — delays and the CLINT timer

| Function | |
|---|---|
| `delay_us(us)`, `delay_ms(ms)` | busy wait on `mcycle`, wrap-safe |
| `micros()`, `millis()` | 32-bit, wrap ~86 s |
| `timer_mtime()` | 64-bit `mtime` |
| `timer_arm_us(us)` | `mtimecmp = mtime + us`, written hi=all-ones / lo / hi (no spurious match) |
| `timer_cancel()`, `timer_pending()` | disarm; read `mip.MTIP` |
| `timer_irq_enable/disable()` | `mie.MTIE` |

`CLINT_MSIP` (`+0x0`) is the software interrupt. MTIP stays pending until the
handler re-arms or cancels.

### `plic.h` — external interrupts (SiFive PLIC)

| Function | |
|---|---|
| `plic_enable(src)` / `plic_disable(src)` | priority 1 + enable bit (threshold 0) / clear both |
| `plic_attach(src, fn)` / `plic_detach(src)` | per-source handler; hooks the MEI dispatcher |
| `plic_claim()` / `plic_complete(src)` | raw gateway access |
| `plic_pending()` | pending bits |

Source IDs: `PLIC_SRC_UART`=1, `SPI`=3, `GPIO`=4 (`I2C`=2, `FFT`=5, `I2S`=6
reserved for blocks not in the current tops). **Everything resets to 0**: a source interrupts only after
`plic_enable()`. The dispatcher claims, calls your handler, and completes;
your handler must still service the source (drop its line), or it re-pends
right after the complete.

## Buses and pins

### `gpio.h`

| Function | |
|---|---|
| `gpio_pin_mode(pin, GPIO_INPUT/GPIO_OUTPUT)` | direction |
| `gpio_digital_write(pin, v)`, `gpio_digital_read(pin)` | one pin |
| `gpio_write_all(mask)`, `gpio_read_all()` | all pins |
| `gpio_int_arm(pin, type)`, `gpio_int_disarm(pin)` | `GPIO_INT_RISE`/`FALL`/`BOTH`; arm does retype → W1C → enable in that order |
| `gpio_int_status()`, `gpio_int_clear(mask)` | sticky status, W1C (the "service" that drops the line) |
| `gpio_int_config/enable/disable` | the pieces of `arm` |

Use `gpio_int_arm`, not the pieces: out of reset the type is level-high and
the pulled-up pins read 1, so `INT_STATUS` starts all-ones and only clears
after the pin is retyped.

### `spi.h` — master, modes 0-3, manual CS

| Function | |
|---|---|
| `spi_begin_hz(hz, mode)`, `spi_begin(core_hz, hz, mode)` | init |
| `spi_select()`, `spi_deselect()` | CS low / high |
| `spi_transfer(b)`, `spi_transfer_buf(tx, rx, n)` | full duplex (up to 16 bytes in flight) |
| `spi_send(buf, n)`, `spi_read(buf, n)` | write-only / read-only (clocks `0xFF`) |
| `spi_transfer16/32`, `spi_send16/32`, `spi_read16/32` | MSB-first helpers |
| `spi_irq_flags/clear/enable` | IRQ plumbing |

```c
spi_begin_hz(1000000, 0);
spi_select();
unsigned int id = spi_read32();
spi_deselect();
```

### `i2c.h` — master

| Function | |
|---|---|
| `i2c_begin_hz(scl_hz)` | init (100000 / 400000) |
| `i2c_read_reg(a, r, &v)`, `i2c_write_reg(a, r, v)` | one register |
| `i2c_read_regs(a, r, buf, n)`, `i2c_write_regs(a, r, buf, n)` | burst, repeated-START read |
| `i2c_read(a, buf, n)`, `i2c_write(a, buf, n)` | raw, any length |
| `i2c_probe(a)` | `I2C_OK` if a device ACKs |
| `i2c_irq_flags/clear/enable` | IRQ plumbing |

Returns `I2C_OK` (0), `I2C_ERR_NACK` (-1) or `I2C_ERR_ARB` (-2). A NACKed
write is aborted to STOP with the TX FIFO drained.

## Coprocessors

### `fft.h` — radix-2 Q15 FFT, 4..1024 points

| Function | |
|---|---|
| `fft_begin(log2n)` | size, 1/N scaling, forward |
| `fft_set_scale(mask)`, `fft_set_inverse(on)` | per-stage /2 mask; inverse |
| `fft_transform_real(in, re, im)`, `fft_transform(...)` | one-shot: fill, start, wait, swap, read |
| `fft_fill_real(x, n)`, `fft_fill(re, im, n)`, `fft_write*`, `fft_clear(n)` | write the CPU buffer |
| `fft_start()`, `fft_wait()`, `fft_swap()` | launch + swap buffers / wait / swap without launch |
| `fft_read_all(re, im, n)`, `fft_read*` | read results |
| `fft_power(k)`, `fft_mag(k)`, `fft_peak_bin(a, b)`, `fft_bin_hz(k, fs, n)` | analysis (`fft_mag` ≈ max + 3·min/8, within 6.8%) |
| `fft_irq_enable/disable/clear/pending()` | DONE → PLIC source 5 |

Streaming uses two ping-pong buffers; `fft_start()` hands your filled buffer
to the engine and gives you back the previous result, so the loop order is
fixed — **wait, start, read, fill**:

```c
fft_begin(8);
fft_fill_real(a, 256); fft_start();     /* prime */
fft_fill_real(b, 256);
for (;;) {
    fft_wait(); fft_start();
    fft_read_all(re, im, 256);
    fft_fill_real(next, 256);
}
```

Output is in natural order; every write saturates. Cost `(LOG2N + odd) ×
(N/2 + 4)` cycles (~103 µs at N = 1024); for large N the MMIO fill costs more
than the transform. Example: `sim/sw/peri/fft`.

### `i2s.h` — I2S receiver, slave or master

| Function | |
|---|---|
| `i2s_begin(wlen, chan, fmt)` | `I2S_WLEN_8/16/24/32`, `I2S_CHAN_STEREO/LEFT/RIGHT`, `I2S_FMT_I2S/LJ` |
| `i2s_master_hz(fs, slot)` → actual fs | generate BCLK/LRCK; `i2s_master_off()` |
| `i2s_read(&s)` → channel or -1 | non-blocking; `i2s_read_wait`, `i2s_read_buf`, `i2s_read_frame(&l, &r)` |
| `i2s_level()`, `i2s_available()`, `i2s_flush()` | FIFO state |
| `i2s_overrun()`, `i2s_overrun_clear()` | sticky overrun |
| `i2s_set_watermark(n)`, `i2s_irq_enable(rx, ovr)` | level IRQ while level ≥ n → PLIC source 6 |
| `i2s_pin_levels()`, `i2s_end()` | debug; disable |

```c
unsigned int fs = i2s_master_hz(15625, 32);   /* INMP441: clock it ourselves */
i2s_begin(I2S_WLEN_24, I2S_CHAN_LEFT, I2S_FMT_I2S);
```

**Use the rate `i2s_master_hz` returns**: only exact divisors of the core clock
are reachable (15625 Hz yes, 16000 Hz no). Samples are sign-extended to 32
bits. The FIFO is 16 words (~1 ms at 15625 Hz mono), so a polling loop must
come back faster than that. External masters need `f(core) ≥ 4·f(BCLK)`.
Example: `sim/sw/peri/i2s`.

## Device drivers

| Header | Main calls | Notes |
|---|---|---|
| `w25q.h` (SPI NOR) | `w25q_begin_hz`, `w25q_present`, `w25q_jedec_id`, `w25q_read`, `w25q_write`, `w25q_erase_sector/block32k/block64k/chip` | write splits at pages and blocks until done; programming only clears bits, erase is ≥ 4 KiB |
| `mcp3208.h` (SPI ADC) | `mcp3208_begin(hz)`, `mcp3208_read(ch)`, `mcp3208_centred(ch)`, `mcp3208_read_diff(pair)` | `-DMCP3208_BITS=10` for MCP3008; unipolar, bias audio to Vref/2 |
| `ssd1306.h` (128×64 OLED) | `ssd1306_begin(0x3C)`, `ssd1306_clear`, `_pixel`, `_line`, `_rect`, `_fill_rect`, `ssd1306_update()`, `ssd1306_update_page(p)` | 1 KiB framebuffer; see below |
| `ssd1306_text.h` | `ssd1306_text`, `_text_scaled`, `_int`, `_fixed`, `_text_width` | include instead of `ssd1306.h`; 5×7 font, ASCII 0x20-0x5A (no lowercase) |
| `ds3231.h` (RTC) | `ds3231_time_invalid`, `ds3231_get_time/set_time(struct ds3231_time *)`, `ds3231_get_temp_x4` | binary fields, 24 h, dow 0 = Sunday |
| `bmp280.h` (pressure) | `bmp280_begin(BMP280_ADDR_A/B)`, `bmp280_measure(&t_x100, &pa)` | forced mode, Bosch integer compensation |

**OLED with a real-time input:** a full `ssd1306_update()` is ~25 ms at
400 kHz, far longer than a 16-word I2S FIFO. Use `ssd1306_update_page(p)`,
which sends `SSD1306_CHUNK` (24) bytes at a time and calls
`ssd1306_yield_fn` between chunks — point it at your FIFO drain — and only
push pages that changed (`sim/sw/guitar_tuner` does both).

## Recipe: interrupts end to end

```c
#include "plic.h"          /* the only TU including sys.h / plic.h */
#include "gpio.h"

static void gpio_isr(unsigned int src)
{
    (void)src;
    gpio_int_clear(gpio_int_status());   /* service = drop the line */
}

int main(void)
{
    sys_isr_install();
    gpio_int_arm(0, GPIO_INT_RISE);
    plic_attach(PLIC_SRC_GPIO, gpio_isr);
    plic_enable(PLIC_SRC_GPIO);
    sys_irq_source_enable(SYS_MIE_MEIE);
    sys_irq_global_enable();
    for (;;)
        sys_wfi();
}
```

Self-checking oracles write `0x600D`/`0xBAD` to a D-mem word and park; see
`sim/sw/peri/*` for the pattern and `make regress` to run them.
