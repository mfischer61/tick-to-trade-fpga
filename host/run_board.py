"""Stream the synthetic feed to the Arty over USB-UART and check orders.

    pip install pyserial
    python host/run_board.py --port COM5 --msgs 20000

Messages go out in chunks; the script waits for the board's output to go
quiet between chunks so the 1 KB TX FIFO never overflows. At 1 Mbaud a byte
takes 1,000 core cycles, so the 20-cycle rate limit never binds on the
board; the golden model is run with the same spacing.
"""
import argparse
import sys
import time
from pathlib import Path

import serial

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "model"))
from market import Config, Golden, dec_order, generate  # noqa: E402

CYCLES_PER_BYTE = 1000   # 100 MHz, 1 Mbaud, 10 bits per byte


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", required=True)
    ap.add_argument("--baud", type=int, default=1_000_000)
    ap.add_argument("--msgs", type=int, default=20_000)
    ap.add_argument("--seed", type=int, default=7)
    ap.add_argument("--chunk", type=int, default=50)
    a = ap.parse_args()

    msgs = generate(a.msgs, seed=a.seed)
    cfg = Config()                          # must match arty_top.sv constants
    g = Golden(cfg)
    t = 0
    for i, m in enumerate(msgs):
        t += len(m.raw) * CYCLES_PER_BYTE
        g.step(m, t, i)

    rx = bytearray()
    t0 = time.perf_counter()
    with serial.Serial(a.port, a.baud, timeout=0.05) as s:
        s.reset_input_buffer()
        for k in range(0, len(msgs), a.chunk):
            s.write(b"".join(m.raw for m in msgs[k:k + a.chunk]))
            s.flush()
            idle = 0
            while idle < 3:
                b = s.read(4096)
                if b:
                    rx += b
                    idle = 0
                else:
                    idle += 1
    dt = time.perf_counter() - t0

    assert len(rx) % 14 == 0, f"partial order frame ({len(rx)} bytes)"
    got = [dec_order(bytes(rx[i:i + 14])) for i in range(0, len(rx), 14)]
    exp = [{k: o[k] for k in ("token", "side", "qty", "px")} for o in g.orders]
    bad = [i for i, (x, y) in enumerate(zip(got, exp)) if x != y]
    print(f"messages sent : {len(msgs)}")
    print(f"orders board  : {len(got)}")
    print(f"orders model  : {len(exp)}")
    print(f"mismatches    : {len(bad) + abs(len(got) - len(exp))}")
    print(f"wall time     : {dt:.1f} s")
    if bad or len(got) != len(exp):
        sys.exit(1)
    print("PASS: every board order matches the golden model")


if __name__ == "__main__":
    main()
