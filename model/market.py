"""Synthetic market data generator, wire encoders and the Python golden model.

The golden model mirrors the RTL message-by-message: it applies each feed
message to a 4-level book, runs the imbalance strategy on every level
update, and applies the same risk checks. The rate-limit check is cycle
based, so the model takes the cycle on which each message's last byte was
accepted (measured by the testbench).
"""
from __future__ import annotations

import random
import struct
from dataclasses import dataclass, field

LEVELS = 4


# --------------------------------------------------------------------------- wire
def enc_level(side_bid: bool, level: int, price: int, qty: int) -> bytes:
    return b"L" + (b"B" if side_bid else b"S") + bytes([level]) + struct.pack(">II", price, qty)


def enc_trade(side_bid: bool, price: int, qty: int) -> bytes:
    return b"T" + (b"B" if side_bid else b"S") + struct.pack(">II", price, qty)


def dec_order(b: bytes) -> dict:
    assert len(b) == 14 and b[0:1] == b"O", b
    token, side, qty, px = struct.unpack(">IcII", b[1:])
    return {"token": token, "side": side.decode(), "qty": qty, "px": px}


# ---------------------------------------------------------------------- generator
@dataclass
class Msg:
    raw: bytes
    kind: str          # 'L' or 'T'
    side_bid: bool = False
    level: int = 0
    price: int = 0
    qty: int = 0


def _rand_qty(rng: random.Random) -> int:
    # heavy-tailed displayed size, occasionally very large (imbalance events)
    q = int(rng.lognormvariate(4.0, 0.9)) + 1
    if rng.random() < 0.08:
        q *= rng.randint(4, 12)
    return min(q, 50_000)


def generate(n_msgs: int, seed: int = 1, start_mid: int = 10_000) -> list[Msg]:
    """Random-walk book. Spread is 1 tick most of the time, sometimes 2."""
    rng = random.Random(seed)
    bid = start_mid
    ask = start_mid + 1
    bq = [_rand_qty(rng) for _ in range(LEVELS)]
    aq = [_rand_qty(rng) for _ in range(LEVELS)]
    out: list[Msg] = []

    def emit_side(is_bid: bool):
        top = bid if is_bid else ask
        qs = bq if is_bid else aq
        for lvl in range(LEVELS):
            px = top - lvl if is_bid else top + lvl
            out.append(Msg(enc_level(is_bid, lvl, px, qs[lvl]), "L", is_bid, lvl, px, qs[lvl]))

    emit_side(True)
    emit_side(False)
    while len(out) < n_msgs:
        r = rng.random()
        if r < 0.60:                                    # size change at one level
            is_bid = rng.random() < 0.5
            lvl = min(int(rng.expovariate(1.2)), LEVELS - 1)
            qs = bq if is_bid else aq
            qs[lvl] = _rand_qty(rng)
            top = bid if is_bid else ask
            px = top - lvl if is_bid else top + lvl
            out.append(Msg(enc_level(is_bid, lvl, px, qs[lvl]), "L", is_bid, lvl, px, qs[lvl]))
        elif r < 0.75:                                  # trade print
            is_bid = rng.random() < 0.5
            px = ask if is_bid else bid
            q = rng.randint(1, 200)
            out.append(Msg(enc_trade(is_bid, px, q), "T", is_bid, 0, px, q))
        else:                                           # price move
            step = rng.choice([-1, 1])
            wide = rng.random() < 0.25
            bid += step
            ask = bid + (2 if wide else 1)
            for i in range(LEVELS):
                bq[i] = _rand_qty(rng)
                aq[i] = _rand_qty(rng)
            emit_side(True)
            emit_side(False)
    return out[:n_msgs]


# ------------------------------------------------------------------- golden model
@dataclass
class Config:
    imb_sh: int = 2          # ratio = 2**imb_sh
    clip: int = 100
    max_qty: int = 100
    max_pos: int = 1_000
    min_gap: int = 20
    kill: bool = False


@dataclass
class Golden:
    cfg: Config
    bpx: list = field(default_factory=lambda: [0] * LEVELS)
    bqt: list = field(default_factory=lambda: [0] * LEVELS)
    apx: list = field(default_factory=lambda: [0] * LEVELS)
    aqt: list = field(default_factory=lambda: [0] * LEVELS)
    position: int = 0
    last_accept: int | None = None
    token: int = 1
    orders: list = field(default_factory=list)
    signals: int = 0
    rej: dict = field(default_factory=lambda: {"kill": 0, "qty": 0, "pos": 0, "rate": 0})

    def step(self, m: Msg, t_last: int, msg_index: int):
        if m.kind != "L":
            return
        if m.side_bid:
            self.bpx[m.level], self.bqt[m.level] = m.price, m.qty
        else:
            self.apx[m.level], self.aqt[m.level] = m.price, m.qty
        bbp, bbq, bap, baq = self.bpx[0], self.bqt[0], self.apx[0], self.aqt[0]
        c = self.cfg
        tight = bbq != 0 and baq != 0 and bap == bbp + 1
        buy = tight and bbq >= (baq << c.imb_sh)
        sell = tight and baq >= (bbq << c.imb_sh)
        if not (buy or sell):
            return
        self.signals += 1
        if buy:
            side, px, q = True, bap, min(baq, c.clip)
        else:
            side, px, q = False, bbp, min(bbq, c.clip)
        since = 0xFFFF if self.last_accept is None else min(0xFFFF, t_last - self.last_accept - 1)
        new_pos = self.position + (q if side else -q)
        if c.kill:
            self.rej["kill"] += 1
        elif q == 0 or q > c.max_qty:
            self.rej["qty"] += 1
        elif abs(new_pos) > c.max_pos:
            self.rej["pos"] += 1
        elif since < c.min_gap:
            self.rej["rate"] += 1
        else:
            self.position = new_pos
            self.last_accept = t_last
            self.orders.append({"token": self.token, "side": "B" if side else "S",
                                "qty": q, "px": px, "trigger": msg_index})
            self.token += 1
