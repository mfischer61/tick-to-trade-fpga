"""cocotb testbench for tick_to_trade.

Drives synthetic feed bytes, captures order bytes, and checks every order
against the Python golden model (side, price, qty, token, and order of
arrival). Measures tick-to-trade latency in clock cycles: the edge on which
the last byte of the triggering message is accepted to the edge on which the
first order byte is driven.
"""
import json
import os
import random
import sys
from collections import Counter
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "model"))
from market import Config, Golden, dec_order, enc_level, generate  # noqa: E402

N_MSGS = int(os.environ.get("N_MSGS", "20000"))
SEED = int(os.environ.get("SEED", "7"))
RESULTS = ROOT / "docs" / "results.json"


class Harness:
    def __init__(self, dut):
        self.dut = dut
        self.cycle = 0
        self.out_bytes = []          # (cycle, byte, last)
        self.orders = []             # (first_byte_cycle, bytes)

    async def clock_counter(self):
        while True:
            await RisingEdge(self.dut.clk)
            self.cycle += 1

    async def monitor(self):
        cur, start = bytearray(), None
        while True:
            await RisingEdge(self.dut.clk)
            await ReadOnly()
            if int(self.dut.out_valid.value):
                if not cur:
                    start = self.cycle
                cur.append(int(self.dut.out_data.value))
                if int(self.dut.out_last.value):
                    self.orders.append((start, bytes(cur)))
                    cur = bytearray()

    async def reset(self, cfg: Config):
        d = self.dut
        d.in_valid.value = 0
        d.in_data.value = 0
        d.cfg_imb_sh.value = cfg.imb_sh
        d.cfg_clip.value = cfg.clip
        d.cfg_max_qty.value = cfg.max_qty
        d.cfg_max_pos.value = cfg.max_pos
        d.cfg_min_gap.value = cfg.min_gap
        d.cfg_kill.value = int(cfg.kill)
        d.rst.value = 1
        for _ in range(5):
            await RisingEdge(d.clk)
        d.rst.value = 0
        await RisingEdge(d.clk)

    async def send(self, msgs, gap_prob=0.0, rng=None, raw_junk=None):
        """Drive messages; returns list of cycles on which each last byte was accepted."""
        d = self.dut
        t_last = []
        for i, m in enumerate(msgs):
            if raw_junk and i in raw_junk:
                for b in raw_junk[i]:
                    d.in_valid.value, d.in_data.value = 1, b
                    await RisingEdge(d.clk)
            raw = m.raw
            for j, b in enumerate(raw):
                while rng and rng.random() < gap_prob:
                    d.in_valid.value = 0
                    await RisingEdge(d.clk)
                d.in_valid.value, d.in_data.value = 1, b
                await RisingEdge(d.clk)
                if j == len(raw) - 1:
                    # byte was sampled on the edge we just waited for
                    t_last.append(self.cycle)
        d.in_valid.value = 0
        for _ in range(60):
            await RisingEdge(d.clk)
        return t_last


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 4, unit="ns").start())   # 250 MHz sim clock
    h = Harness(dut)
    cocotb.start_soon(h.clock_counter())
    cocotb.start_soon(h.monitor())
    return h


def check_against_golden(h, msgs, t_last, cfg):
    g = Golden(cfg)
    for i, (m, t) in enumerate(zip(msgs, t_last)):
        g.step(m, t, i)
    got = [dec_order(b) for _, b in h.orders]
    exp = [{k: o[k] for k in ("token", "side", "qty", "px")} for o in g.orders]
    assert len(got) == len(exp), f"order count: rtl={len(got)} model={len(exp)}"
    for k, (a, b) in enumerate(zip(got, exp)):
        assert a == b, f"order {k} mismatch: rtl={a} model={b}"
    lat = [h.orders[k][0] - t_last[o["trigger"]] for k, o in enumerate(g.orders)]
    return g, lat


@cocotb.test()
async def test_random_feed_vs_golden(dut):
    """Long random feed, back-to-back bytes, every order checked vs model."""
    cfg = Config()
    h = await start(dut)
    await h.reset(cfg)
    msgs = generate(N_MSGS, seed=SEED)
    t0 = h.cycle
    t_last = await h.send(msgs)
    cycles = t_last[-1] - t0
    g, lat = check_against_golden(h, msgs, t_last, cfg)

    hist = Counter(lat)
    assert len(hist) == 1, f"latency not deterministic: {hist}"
    assert int(dut.msgs_decoded.value) == len(msgs)
    assert int(dut.orders_dropped.value) == 0
    rtl_rej = {"kill": int(dut.rej_kill.value), "qty": int(dut.rej_qty.value),
               "pos": int(dut.rej_pos.value), "rate": int(dut.rej_rate.value)}
    assert rtl_rej == g.rej, f"reject counters: rtl={rtl_rej} model={g.rej}"
    assert int(dut.position.value.to_signed()) == g.position

    nbytes = sum(len(m.raw) for m in msgs)
    res = {
        "test": "random_feed_vs_golden",
        "messages": len(msgs),
        "feed_bytes": nbytes,
        "cycles": cycles,
        "msgs_per_cycle": round(len(msgs) / cycles, 4),
        "signals": g.signals,
        "orders": len(g.orders),
        "orders_matched_model": len(g.orders),
        "risk_rejects": g.rej,
        "final_position": g.position,
        "latency_cycles": sorted(hist.items()),
    }
    dut._log.info(json.dumps(res))
    _save(res)


@cocotb.test()
async def test_random_gaps(dut):
    """Same check with random idle cycles inside messages (bursty input)."""
    cfg = Config(min_gap=30)
    h = await start(dut)
    await h.reset(cfg)
    msgs = generate(max(2000, N_MSGS // 5), seed=SEED + 1)
    t_last = await h.send(msgs, gap_prob=0.3, rng=random.Random(SEED))
    g, lat = check_against_golden(h, msgs, t_last, cfg)
    hist = Counter(lat)
    assert len(hist) == 1, f"latency not deterministic: {hist}"
    _save({"test": "random_gaps", "messages": len(msgs), "orders": len(g.orders),
           "latency_cycles": sorted(hist.items())})


@cocotb.test()
async def test_parse_error_resync(dut):
    """Junk bytes between messages are flagged and the parser resyncs."""
    cfg = Config()
    h = await start(dut)
    await h.reset(cfg)
    msgs = generate(3000, seed=SEED + 2)
    rng = random.Random(3)
    junk_bytes = [b for b in range(256) if b not in (ord("L"), ord("T"))]
    junk = {i: [rng.choice(junk_bytes) for _ in range(rng.randint(1, 4))]
            for i in rng.sample(range(1, len(msgs)), 200)}
    t_last = await h.send(msgs, raw_junk=junk)
    check_against_golden(h, msgs, t_last, cfg)
    assert int(dut.parse_errs.value) == sum(len(v) for v in junk.values())
    assert int(dut.msgs_decoded.value) == len(msgs)
    _save({"test": "parse_error_resync", "junk_bytes": sum(len(v) for v in junk.values()),
           "messages": len(msgs)})


@cocotb.test()
async def test_risk_limits(dut):
    """Tight limits: position cap and max qty must block orders, matching model."""
    cfg = Config(max_pos=150, max_qty=60, clip=100, min_gap=20)
    h = await start(dut)
    await h.reset(cfg)
    msgs = generate(5000, seed=SEED + 3)
    t_last = await h.send(msgs)
    g, _ = check_against_golden(h, msgs, t_last, cfg)
    assert g.rej["qty"] > 0 and g.rej["pos"] > 0
    assert abs(int(dut.position.value.to_signed())) <= cfg.max_pos
    _save({"test": "risk_limits", "orders": len(g.orders), "risk_rejects": g.rej})


@cocotb.test()
async def test_kill_switch(dut):
    """Kill switch blocks every order."""
    cfg = Config(kill=True)
    h = await start(dut)
    await h.reset(cfg)
    msgs = generate(3000, seed=SEED + 4)
    t_last = await h.send(msgs)
    g, _ = check_against_golden(h, msgs, t_last, cfg)
    assert len(h.orders) == 0 and g.rej["kill"] > 0
    _save({"test": "kill_switch", "blocked": g.rej["kill"]})


@cocotb.test()
async def test_directed_buy(dut):
    """Hand-built book: heavy bid vs thin ask at a 1-tick spread -> one BUY at the ask."""
    cfg = Config()
    h = await start(dut)
    await h.reset(cfg)

    class M:  # minimal message wrapper
        def __init__(self, raw):
            self.raw = raw
    seq = [M(enc_level(False, 0, 10001, 20)),   # ask 20 @ 10001
           M(enc_level(True, 0, 10000, 79)),    # bid 79: 79 < 4*20, no signal
           M(enc_level(True, 0, 10000, 80))]    # bid 80 >= 80 -> BUY 20 @ 10001
    await h.send(seq)
    assert len(h.orders) == 1
    o = dec_order(h.orders[0][1])
    assert o == {"token": 1, "side": "B", "qty": 20, "px": 10001}, o


def _save(entry):
    data = {}
    if RESULTS.exists():
        data = json.loads(RESULTS.read_text())
    data[entry["test"]] = entry
    RESULTS.write_text(json.dumps(data, indent=2))
