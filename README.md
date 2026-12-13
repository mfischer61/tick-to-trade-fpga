# tick-to-trade-fpga

A tick-to-trade pipeline in SystemVerilog: market data bytes in, order bytes out, with a fixed **5-cycle** latency from the last byte of a market data message to the first byte of the order. Verified against a Python golden model with cocotb, and built for the Digilent Arty A7-100T.

```
feed bytes ─► feed_parser ─► book ─► strategy ─► risk_gate ─► order_encoder ─► order bytes
   (ITCH-style)   1 cycle    1 cycle   1 cycle     1 cycle       1 cycle      (OUCH-style)
```

## What each stage does

| Stage | File | Job |
|---|---|---|
| Feed parser | `rtl/feed_parser.sv` | Byte-serial decoder for a simplified ITCH-style market-by-price feed (`L` level update, 11 B; `T` trade, 10 B). Flags bad type bytes and resyncs on the next valid one. |
| Book | `rtl/book.sv` | 4 levels per side in registers. Publishes top of book from next state, so the update that triggered it is already applied. Precomputes `bid+1` and `qty << ratio` so the next stage needs only compares. |
| Strategy | `rtl/strategy.sv` | Top-of-book imbalance taker. When the spread is one tick and one side of the touch is ≥ 2^k times the other, cross the spread to take the thin side. Clip = min(displayed size, max clip). |
| Risk gate | `rtl/risk_gate.sv` | Kill switch, max order size, max long/short exposure (headroom registers instead of add→abs→compare), minimum cycles between orders. Counts rejects per reason. |
| Order encoder | `rtl/order_encoder.sv` | Serializes a 14-byte OUCH-style enter-order message (`O`, token, side, qty, price). |

## Results

All numbers below come from the files in this repo and can be reproduced with the commands under "Run it".

**Simulation (cocotb + Icarus Verilog), `docs/results.json`**

| | |
|---|---|
| Messages in the main regression | 200,000 (2.19 MB of feed) |
| Orders generated | 17,864, every one matching the golden model (side, price, qty, token, order) |
| Tick-to-trade latency | **5 cycles for all 17,864 orders**, no variation |
| Same check with random idle cycles in the input | 40,000 messages, 3,152 orders, still 5 cycles every time |
| Risk tests | position cap, size cap and rate limit rejects match the model exactly; kill switch blocks all orders |
| Parser robustness | 498 junk bytes injected, all flagged, every real message still decoded |
| Board-level sim (UART in → core → FIFO → UART out) | 600 messages, 83 orders, all match the model |

At the Arty's 100 MHz clock, 5 cycles is **50 ns**.

**Timing on an open-source flow (Yosys + nextpnr, Lattice ECP5-25F, speed 8)**

| | |
|---|---|
| Fmax (3 placement seeds) | 147-154 MHz |
| Resources (core + I/O wrapper) | 1,411 flip-flops, 1,536 LUT4, 465 carry cells, 0 DSP |

The first build closed at 83 MHz. Each fix below came from reading the critical path report, and latency stayed at 5 cycles through all of them:

1. Risk exposure check: replaced the add→abs→compare chain with long/short headroom registers. That exposed the strategy's multiplier as the next critical path.
2. Imbalance multiply: moved it into the book stage (117 MHz), then made it a power-of-two shift (133 MHz).
3. Size and exposure compares: moved them into the strategy stage, so the risk gate is a single AND (135 MHz).
4. Spread check: changed `ask == bid + 1` into an equality against a precomputed `bid+1` (147-154 MHz).

Artix-7 timing for the Arty comes from Vivado: run `board/arty_a7/build.tcl` and read `build/arty/fmax.txt`.

**Software comparison (`sw_baseline/t2t.c`, same logic in C, gcc -O3)**

| | p50 | p99 | p99.9 | max |
|---|---|---|---|---|
| C, application logic only | 25 ns | ~40 ns | ~50 ns | **17-36 µs** |
| FPGA core @ 100 MHz | 50 ns | 50 ns | 50 ns | **50 ns** |

The software median is fast because the logic is tiny and lives in cache. The difference is the tail: the OS can preempt the process at any time, which shows up as rare 17-36 µs spikes. The FPGA path has no tail at all. Neither number includes the network or the kernel, which is where most real software latency goes.

## Run it

```bash
pip install cocotb pytest
sudo apt install iverilog yosys nextpnr-ecp5        # sim + open-source timing

cd tb && make                       # core regression (N_MSGS=200000 make for the full run)
cd tb && make -f Makefile.board     # Arty top through its UART pins

cd synth && yosys -q synth.ys && nextpnr-ecp5 --25k --package CABGA381 --speed 8 \
    --json build/top.json --freq 200

cd sw_baseline && python gen_feed.py 200000 feed.bin && gcc -O3 -march=native -o t2t t2t.c && ./t2t feed.bin
```

## On the Arty A7-100T

```bash
vivado -mode batch -source board/arty_a7/build.tcl     # bitstream + timing + utilization
vivado -mode batch -source board/arty_a7/program.tcl   # program over JTAG
pip install pyserial
python host/run_board.py --port COM5 --msgs 20000      # stream feed, check every order
```

The board top (`board/arty_a7/arty_top.sv`) takes the feed over the on-board USB-UART at 1 Mbaud and sends orders back through a 1 KB FIFO. BTN0 resets, SW0 is the kill switch, and the LEDs show heartbeat, order sent, parse error and FIFO overflow.

## Limits

- The input is one byte per cycle. A real 10/25G feed handler uses a 64-bit datapath and Ethernet/UDP framing. The Arty has no SFP+ port, so UART stands in for the network here.
- The book is market-by-price with 4 levels. A full ITCH book tracks individual orders by ID.
- Exposure assumes every order fills. There is no fill or cancel feedback path.
- The feed is synthetic, a random-walk book with heavy-tailed sizes. The strategy is there to exercise the pipeline, not to make money.

## Layout

```
rtl/          core RTL
tb/           cocotb tests (core + board-level)
model/        feed generator, wire encoders, golden model
synth/        Yosys/nextpnr flow + I/O wrapper
board/arty_a7 Arty A7-100T top, UART, XDC, Vivado scripts
host/         pyserial board runner
sw_baseline/  C reference for latency comparison
docs/         regression results
```
