# Rebuild bitstream & XSA after adas_pipeline_top.v sticky-done + zero-offset single-shot replay patch.
set proj_dir [pwd]
set xpr_path [file join $proj_dir "Adas_2.xpr"]
set out_dir  [file join $proj_dir "reports" "final_vitis_ready"]
file mkdir $out_dir

open_project $xpr_path
set xdc_files [get_files -quiet *timing_100mhz.xdc]
if {[llength $xdc_files] > 0} {
    set_property is_enabled false $xdc_files
}

set bd_file [get_files -quiet *design_1.bd]
open_bd_design $bd_file
update_module_reference design_1_adas_pipeline_top_0_0
validate_bd_design
save_bd_design
generate_target all $bd_file
close_bd_design [current_bd_design]

catch { create_ip_run $bd_file }
set mref_run [get_runs -quiet design_1_adas_pipeline_top_0_0_synth_1]
if {[llength $mref_run] > 0} {
    reset_run design_1_adas_pipeline_top_0_0_synth_1
}
reset_run synth_1

launch_runs impl_1 -to_step route_design -jobs 8
wait_on_run impl_1
set impl_status [get_property STATUS [get_runs impl_1]]
puts "IMPL_1 STATUS: ${impl_status}"
if {[string match "*ERROR*" $impl_status] || [string match "*Failed*" $impl_status]} {
    puts "ERROR: impl_1 failed!"
    exit 1
}

open_run impl_1
report_utilization -file [file join $out_dir "utilization_impl.rpt"]
report_timing_summary -delay_type min_max -max_paths 10 -input_pins -routable_nets -file [file join $out_dir "timing_summary.rpt"]
report_drc -file [file join $out_dir "drc.rpt"]

set ramb36_cnt [llength [get_cells -hierarchical -filter {REF_NAME == RAMB36E1}]]
set ramb18_cnt [llength [get_cells -hierarchical -filter {REF_NAME == RAMB18E1}]]
set dsp_cnt    [llength [get_cells -hierarchical -filter {REF_NAME == DSP48E1}]]
set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
set fail_setup [llength [get_timing_paths -delay_type max -max_paths 1000 -slack_lesser_than 0.000]]
set fail_hold  [llength [get_timing_paths -delay_type min -max_paths 1000 -slack_lesser_than 0.000]]

puts "=== GATE CHECK ==="
puts "  RAMB36E1=${ramb36_cnt} RAMB18E1=${ramb18_cnt} DSP48E1=${dsp_cnt}"
puts "  WNS=${wns} WHS=${whs} FAIL_SETUP=${fail_setup} FAIL_HOLD=${fail_hold}"

set fh [open [file join $out_dir "gate_summary.txt"] "w"]
puts $fh "RAMB36E1=$ramb36_cnt"
puts $fh "RAMB18E1=$ramb18_cnt"
puts $fh "DSP48E1=$dsp_cnt"
puts $fh "WNS=$wns"
puts $fh "WHS=$whs"
puts $fh "FAIL_SETUP=$fail_setup"
puts $fh "FAIL_HOLD=$fail_hold"

if {$wns < 0.0 || $whs < 0.0 || $fail_setup > 0 || $fail_hold > 0 || $ramb36_cnt < 24 || $ramb18_cnt < 56 || $dsp_cnt < 80} {
    puts $fh "GATE=FAIL"
    close $fh
    exit 2
}
puts $fh "GATE=PASS"
close $fh
close_design

launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
set bit_status [get_property STATUS [get_runs impl_1]]
puts "BITSTREAM STATUS: ${bit_status}"
if {[string match "*ERROR*" $bit_status] || [string match "*Failed*" $bit_status]} {
    exit 3
}

open_run impl_1
set xsa_path [file join $proj_dir "design_1_wrapper.xsa"]
write_hw_platform -fixed -include_bit -force -file $xsa_path
puts "=== EXPORTED XSA: ${xsa_path} ==="
close_design
close_project
exit 0
