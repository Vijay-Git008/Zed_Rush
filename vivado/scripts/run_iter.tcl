# Autonomous RTL & Timing-Closure Loop runner for Adas_2 (Vivado 2024.2)
# Usage: vivado -mode batch -source run_iter.tcl -tclargs <iter_num>

set iter_num [lindex $argv 0]
if {$iter_num eq ""} {
    set iter_num "1"
}

set proj_dir [pwd]
set xpr_path [file join $proj_dir "Adas_2.xpr"]
set out_dir  [file join $proj_dir "reports" "iter${iter_num}"]
file mkdir $out_dir

puts "=== ITER ${iter_num}: Opening project ${xpr_path} ==="
open_project $xpr_path

# Keep timing_100mhz.xdc disabled during BD synthesis to avoid conflicting clocks with FCLK_CLK0
set xdc_files [get_files -quiet *timing_100mhz.xdc]
if {[llength $xdc_files] > 0} {
    set_property is_enabled false $xdc_files
    puts "Disabled timing_100mhz.xdc"
}

# Refresh adas_pipeline_top module reference inside design_1.bd
puts "=== ITER ${iter_num}: Refreshing module reference ==="
set bd_file [get_files -quiet *design_1.bd]
open_bd_design $bd_file
catch { update_module_reference design_1_adas_pipeline_top_0_0 } umr_msg
puts "update_module_reference msg: ${umr_msg}"

# Log address map sanity check
set addr_segs [get_bd_addr_segs -hierarchical]
puts "=== Address Segments Check ==="
foreach s $addr_segs {
    set off [get_property OFFSET $s]
    set rng [get_property RANGE $s]
    puts "  $s : OFFSET=$off RANGE=$rng"
}
validate_bd_design
save_bd_design
close_bd_design [current_bd_design]

# Only rebuild the changed OOC module ref + top synth_1
puts "=== ITER ${iter_num}: Re-synthesizing design_1_adas_pipeline_top_0_0_synth_1 ==="
set mref_run [get_runs -quiet design_1_adas_pipeline_top_0_0_synth_1]
if {[llength $mref_run] > 0} {
    reset_run design_1_adas_pipeline_top_0_0_synth_1
    launch_runs design_1_adas_pipeline_top_0_0_synth_1 -jobs 8
    wait_on_run design_1_adas_pipeline_top_0_0_synth_1
    set mref_status [get_property STATUS [get_runs design_1_adas_pipeline_top_0_0_synth_1]]
    puts "MREF SYNTH STATUS: ${mref_status}"
    if {[string match "*ERROR*" $mref_status] || [string match "*Failed*" $mref_status]} {
        puts "ERROR: Module ref synthesis failed!"
        exit 1
    }
    # Copy utilization and vds summary
    set mref_util [file join $proj_dir "Adas_2.runs" "design_1_adas_pipeline_top_0_0_synth_1" "design_1_adas_pipeline_top_0_0_utilization_synth.rpt"]
    if {[file exists $mref_util]} {
        file copy -force $mref_util [file join $out_dir "mref_utilization_synth.rpt"]
    }
}

puts "=== ITER ${iter_num}: Re-synthesizing synth_1 ==="
reset_run synth_1
launch_runs synth_1 -jobs 8
wait_on_run synth_1
set synth_status [get_property STATUS [get_runs synth_1]]
puts "SYNTH_1 STATUS: ${synth_status}"
if {[string match "*ERROR*" $synth_status] || [string match "*Failed*" $synth_status]} {
    puts "ERROR: synth_1 failed!"
    exit 1
}

puts "=== ITER ${iter_num}: Opening synth_1 and running implementation ==="
open_run synth_1 -name netlist_iter
report_clocks -file [file join $out_dir "clocks.rpt"]

opt_design
place_design
phys_opt_design
route_design

report_utilization -file [file join $out_dir "utilization_impl.rpt"]
report_timing_summary -delay_type min_max -report_unconstrained -check_timing_verbose -max_paths 10 -input_pins -routable_nets -file [file join $out_dir "timing_summary.rpt"]
report_timing -delay_type max -max_paths 15 -sort_by slack -input_pins -routable_nets -file [file join $out_dir "top_setup_paths.rpt"]

# Capture machine-readable summary
set worst_setup [get_timing_paths -delay_type max -max_paths 1]
set worst_hold  [get_timing_paths -delay_type min -max_paths 1]
set wns [expr {[llength $worst_setup] > 0 ? [get_property SLACK $worst_setup] : "N/A"}]
set whs [expr {[llength $worst_hold]  > 0 ? [get_property SLACK $worst_hold]  : "N/A"}]

set fh [open [file join $out_dir "summary.txt"] "w"]
puts $fh "ITER=$iter_num"
puts $fh "WNS=$wns"
puts $fh "WHS=$whs"
close $fh

puts "=== ITER ${iter_num} DONE: WNS=${wns} ns, WHS=${whs} ns ==="
close_project
exit 0
