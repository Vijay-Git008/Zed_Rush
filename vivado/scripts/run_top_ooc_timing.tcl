# Un-pruned full-pipeline 100 MHz timing closure check for adas_pipeline_top
# Ensures M1-M3 (Canny), M4 (52 BRAM Hough banks), gray_fb (24 RAMB36), and M5 (Q18 overlay)
# are ALL kept alive, placed, routed, and timed against a 10.000 ns clock matching FCLK_CLK0.
# Usage: vivado -mode batch -nojournal -nolog -source run_top_ooc_timing.tcl -tclargs <iter_label>

set iter_label [lindex $argv 0]
if {$iter_label eq ""} {
    set iter_label "1_ooc"
}

set proj_dir [pwd]
set out_dir  [file join $proj_dir "reports" "iter${iter_label}"]
file mkdir $out_dir

# Read all RTL sources for adas_pipeline_top (no BD xlconstant pruning!)
set rtl_files [list \
    [file join $proj_dir "Adas_2.srcs/sources_1/imports/code normal/win3x3.v"] \
    [file join $proj_dir "Adas_2.srcs/sources_1/imports/code normal/gaussian3x3.v"] \
    [file join $proj_dir "Adas_2.srcs/sources_1/imports/code normal/sobel3x3.v"] \
    [file join $proj_dir "Adas_2.srcs/sources_1/imports/code normal/nms3x3.v"] \
    [file join $proj_dir "Adas_2.srcs/sources_1/imports/code normal/hysteresis3x3.v"] \
    [file join $proj_dir "Adas_2.srcs/sources_1/imports/code normal/canny_front_end.v"] \
    [file join $proj_dir "Adas_2.srcs/sources_1/imports/rtl/m4_hough_accum_bank.v"] \
    [file join $proj_dir "Adas_2.srcs/sources_1/imports/rtl/m4_hough_lane_detector.v"] \
    [file join $proj_dir "Adas_2.srcs/sources_1/imports/rtl/m5_lane_overlay.v"] \
    [file join $proj_dir "Adas_2.srcs/sources_1/new/adas_pipeline_top.v"] \
]

foreach f $rtl_files {
    read_verilog [list $f]
}

synth_design -top adas_pipeline_top -part xc7z020clg484-1 -mode out_of_context

# Match PS7 FCLK_CLK0 = 100 MHz (10.000 ns) with 0.300 ns input jitter
create_clock -name clk_fpga_0 -period 10.000 [get_ports aclk]
set_input_jitter [get_clocks clk_fpga_0] 0.300

report_utilization -file [file join $out_dir "utilization_synth.rpt"]

opt_design
place_design
phys_opt_design
route_design

report_utilization -file [file join $out_dir "utilization_impl.rpt"]
report_clocks -file [file join $out_dir "clocks.rpt"]
report_timing_summary -delay_type min_max -report_unconstrained -check_timing_verbose -max_paths 10 -input_pins -routable_nets -file [file join $out_dir "timing_summary.rpt"]
report_timing -delay_type max -max_paths 20 -sort_by slack -input_pins -routable_nets -file [file join $out_dir "top_setup_paths.rpt"]

set worst_setup [get_timing_paths -delay_type max -max_paths 1]
set worst_hold  [get_timing_paths -delay_type min -max_paths 1]
set wns [expr {[llength $worst_setup] > 0 ? [get_property SLACK $worst_setup] : "N/A"}]
set whs [expr {[llength $worst_hold]  > 0 ? [get_property SLACK $worst_hold]  : "N/A"}]

set fh [open [file join $out_dir "summary.txt"] "w"]
puts $fh "ITER=$iter_label"
puts $fh "WNS=$wns"
puts $fh "WHS=$whs"
close $fh

puts "=== UN-PRUNED ITER ${iter_label} DONE: WNS=${wns} ns, WHS=${whs} ns ==="
exit 0
