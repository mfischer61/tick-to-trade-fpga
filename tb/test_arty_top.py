"""Board-level sim: drive the Arty top through its UART pins and check orders.

Uses a small CLKS_PER_BIT so the sim runs fast. Exercises the UART RX,
core, FIFO and UART TX together, end to end, against the golden model.
"""
import sys
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "model"))
from market import Config, Golden, dec_order, generate  # noqa: E402

CPB = 8  # must match CLKS_PER_BIT passed at compile time


async def uart_send(dut, byte):
    dut.uart_txd_in.value = 0
    await ClockCycles(dut.CLK100MHZ, CPB)
    for i in range(8):
        dut.uart_txd_in.value = (byte >> i) & 1
        await ClockCycles(dut.CLK100MHZ, CPB)
    dut.uart_txd_in.value = 1
    await ClockCycles(dut.CLK100MHZ, CPB)


async def uart_capture(dut, sink):
    while True:
        await RisingEdge(dut.CLK100MHZ)
        if int(dut.uart_rxd_out.value) == 0:
            await ClockCycles(dut.CLK100MHZ, CPB // 2)
            b = 0
            for i in range(8):
                await ClockCycles(dut.CLK100MHZ, CPB)
                b |= int(dut.uart_rxd_out.value) << i
            await ClockCycles(dut.CLK100MHZ, CPB)
            sink.append(b)


@cocotb.test()
async def test_board_uart_end_to_end(dut):
    cocotb.start_soon(Clock(dut.CLK100MHZ, 10, unit="ns").start())
    dut.uart_txd_in.value = 1
    dut.sw.value = 0
    dut.btn.value = 1
    await ClockCycles(dut.CLK100MHZ, 10)
    dut.btn.value = 0
    await ClockCycles(dut.CLK100MHZ, 10)

    rx = []
    cocotb.start_soon(uart_capture(dut, rx))
    msgs = generate(600, seed=11)
    cfg = Config()
    g = Golden(cfg)
    t = 0
    for i, m in enumerate(msgs):
        t += len(m.raw) * CPB * 10
        g.step(m, t, i)

    for k in range(0, len(msgs), 20):          # chunk + drain, like the host script
        for m in msgs[k:k + 20]:
            for b in m.raw:
                await uart_send(dut, b)
        await ClockCycles(dut.CLK100MHZ, CPB * 10 * 14 * 22)

    assert len(rx) % 14 == 0
    got = [dec_order(bytes(rx[i:i + 14])) for i in range(0, len(rx), 14)]
    exp = [{k: o[k] for k in ("token", "side", "qty", "px")} for o in g.orders]
    assert got == exp, f"board={len(got)} model={len(exp)}"
    assert len(got) > 0
    assert int(dut.led.value) & 0b1000 == 0, "TX FIFO overflowed"
    dut._log.info(f"board-level UART sim: {len(msgs)} msgs, {len(got)} orders matched")
