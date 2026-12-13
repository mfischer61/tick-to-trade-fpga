# Vivado non-project build for Arty A7-100T.
# Usage (from repo root):  vivado -mode batch -source board/arty_a7/build.tcl
# Outputs land in build/arty/: bitstream, timing summary, utilization.

set root [file normalize [file dirname [info script]]/../..]
set out  $root/build/arty
file mkdir $out

read_verilog -sv [list \
    $root/rtl/feed_parser.sv \
    $root/rtl/book.sv \
    $root/rtl/strategy.sv \
    $root/rtl/risk_gate.sv \
    $root/rtl/order_encoder.sv \
    $root/rtl/tick_to_trade.sv \
    $root/board/arty_a7/uart.sv \
    $root/board/arty_a7/arty_top.sv ]
read_xdc $root/board/arty_a7/arty_a7_100t.xdc

synth_design -top arty_top -part xc7a100tcsg324-1
opt_design
place_design
phys_opt_design
route_design

report_timing_summary -file $out/timing_summary.rpt
report_utilization    -file $out/utilization.rpt
write_bitstream -force $out/arty_top.bit

# Fmax estimate from worst setup slack at the 10 ns constraint
set wns [get_property SLACK [get_timing_paths -max_paths 1 -setup]]
set fmax [expr {1000.0 / (10.0 - $wns)}]
puts [format "WNS = %.3f ns  ->  Fmax ~= %.1f MHz" $wns $fmax]
set fh [open $out/fmax.txt w]
puts $fh [format "WNS_ns %.3f\nFmax_MHz %.1f" $wns $fmax]
close $fh
