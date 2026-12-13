SIM ?= icarus
TOPLEVEL_LANG = verilog
RTL = $(PWD)/../rtl
VERILOG_SOURCES = $(RTL)/feed_parser.sv $(RTL)/book.sv $(RTL)/strategy.sv \
                  $(RTL)/risk_gate.sv $(RTL)/order_encoder.sv $(RTL)/tick_to_trade.sv
COCOTB_TOPLEVEL = tick_to_trade
COCOTB_TEST_MODULES = test_tick_to_trade
COMPILE_ARGS += -g2012

include $(shell cocotb-config --makefiles)/Makefile.sim
