# Wire axi_gpio_0 into design_1.bd so mode_overlay_replay + M4/M5 status stay live,
# verify BRAM/DSP retention and 100 MHz timing closure, then generate bitstream + .xsa.

set proj_dir [pwd]
set xpr_path [file join $proj_dir "Adas_2.xpr"]
set out_dir  [file join $proj_dir "reports" "final_gpio"]
file mkdir $out_dir

puts "=== STEP 1: Opening project ${xpr_path} ==="
open_project $xpr_path

# Keep timing_100mhz.xdc disabled during BD synthesis
set xdc_files [get_files -quiet *timing_100mhz.xdc]
if {[llength $xdc_files] > 0} {
    set_property is_enabled false $xdc_files
    puts "Disabled timing_100mhz.xdc"
}

puts "=== STEP 2: Opening design_1.bd and updating module ref ==="
set bd_file [get_files -quiet *design_1.bd]
open_bd_design $bd_file
update_module_reference design_1_adas_pipeline_top_0_0

# Remove xlconstant_0 (was permanently tying mode_overlay_replay = 0)
set old_const [get_bd_cells -quiet xlconstant_0]
if {[llength $old_const] > 0} {
    delete_bd_objs [get_bd_nets -quiet -of_objects [get_bd_pins xlconstant_0/dout]]
    delete_bd_objs $old_const
    puts "Removed xlconstant_0"
}

# Expand axi_interconnect_0 from 1 to 2 masters (M00 = axi_vdma_0, M01 = axi_gpio_0)
set_property -dict [list CONFIG.NUM_MI {2}] [get_bd_cells axi_interconnect_0]

# Add dual-channel axi_gpio_0
if {[llength [get_bd_cells -quiet axi_gpio_0]] == 0} {
    create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:2.0 axi_gpio_0
}
set_property -dict [list \
    CONFIG.C_IS_DUAL {1} \
    CONFIG.C_GPIO_WIDTH {1} \
    CONFIG.C_ALL_OUTPUTS {1} \
    CONFIG.C_DOUT_DEFAULT {0x00000000} \
    CONFIG.C_GPIO2_WIDTH {14} \
    CONFIG.C_ALL_INPUTS_2 {1} \
] [get_bd_cells axi_gpio_0]

# Pack M4/M5 status outputs into 14-bit vector for axi_gpio_0 Channel 2
if {[llength [get_bd_cells -quiet xlconcat_0]] == 0} {
    create_bd_cell -type ip -vlnv xilinx.com:ip:xlconcat:2.1 xlconcat_0
}
set_property -dict [list \
    CONFIG.NUM_PORTS {5} \
    CONFIG.IN0_WIDTH {1} \
    CONFIG.IN1_WIDTH {1} \
    CONFIG.IN2_WIDTH {1} \
    CONFIG.IN3_WIDTH {1} \
    CONFIG.IN4_WIDTH {10} \
] [get_bd_cells xlconcat_0]

# Connect status outputs -> xlconcat_0 -> axi_gpio_0/gpio2_io_i
connect_bd_net [get_bd_pins adas_pipeline_top_0/m4_frame_done]      [get_bd_pins xlconcat_0/In0]
connect_bd_net [get_bd_pins adas_pipeline_top_0/m4_busy]            [get_bd_pins xlconcat_0/In1]
connect_bd_net [get_bd_pins adas_pipeline_top_0/m5_frame_done]      [get_bd_pins xlconcat_0/In2]
connect_bd_net [get_bd_pins adas_pipeline_top_0/departure_warning]  [get_bd_pins xlconcat_0/In3]
connect_bd_net [get_bd_pins adas_pipeline_top_0/departure_offset]   [get_bd_pins xlconcat_0/In4]
connect_bd_net [get_bd_pins xlconcat_0/dout]                        [get_bd_pins axi_gpio_0/gpio2_io_i]

# Connect axi_gpio_0/gpio_io_o[0] -> adas_pipeline_top_0/mode_overlay_replay
connect_bd_net [get_bd_pins axi_gpio_0/gpio_io_o]                   [get_bd_pins adas_pipeline_top_0/mode_overlay_replay]

# Connect AXI-Lite control plane M01_AXI -> axi_gpio_0/S_AXI
connect_bd_intf_net [get_bd_intf_pins axi_interconnect_0/M01_AXI] [get_bd_intf_pins axi_gpio_0/S_AXI]

# Connect clocks and active-low reset to existing 100 MHz domain
connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0]        [get_bd_pins axi_interconnect_0/M01_ACLK]
connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0]        [get_bd_pins axi_gpio_0/s_axi_aclk]
connect_bd_net [get_bd_pins rst_ps7_0_100M/peripheral_aresetn]     [get_bd_pins axi_interconnect_0/M01_ARESETN]
connect_bd_net [get_bd_pins rst_ps7_0_100M/peripheral_aresetn]     [get_bd_pins axi_gpio_0/s_axi_aresetn]

# Map axi_gpio_0 at 0x41200000 (64K), keeping axi_vdma_0 at 0x43000000 (64K) and HP0 at 0x0-0x1FFFFFFF
assign_bd_address -target_address_space /processing_system7_0/Data [get_bd_addr_segs axi_gpio_0/S_AXI/Reg] -range 64K -offset 0x41200000

puts "=== Address Segments Verification ==="
foreach s [get_bd_addr_segs -hierarchical] {
    set off [get_property OFFSET $s]
    set rng [get_property RANGE $s]
    puts "  $s : OFFSET=$off RANGE=$rng"
}

validate_bd_design
save_bd_design
generate_target all $bd_file
make_wrapper -files $bd_file -top -force
close_bd_design [current_bd_design]

# Ensure OOC synth runs exist for any newly added BD IPs
update_compile_order -fileset sources_1
catch { create_ip_run $bd_file } ip_run_msg
puts "create_ip_run msg: ${ip_run_msg}"

puts "=== STEP 3: Resetting and running synth_1 + impl_1 to route_design ==="
reset_run design_1_adas_pipeline_top_0_0_synth_1
reset_run synth_1

launch_runs impl_1 -to_step route_design -jobs 8
wait_on_run impl_1
set impl_status [get_property STATUS [get_runs impl_1]]
puts "IMPL_1 STATUS: ${impl_status}"
if {[string match "*ERROR*" $impl_status] || [string match "*Failed*" $impl_status]} {
    puts "ERROR: impl_1 failed!"
    exit 1
}

puts "=== STEP 4: Auditing routed utilization, BRAM/DSP retention, and timing ==="
open_run impl_1
report_clocks -file [file join $out_dir "clocks.rpt"]
report_utilization -file [file join $out_dir "utilization_impl.rpt"]
report_timing_summary -delay_type min_max -report_unconstrained -check_timing_verbose -max_paths 10 -input_pins -routable_nets -file [file join $out_dir "timing_summary.rpt"]
report_timing -delay_type max -max_paths 15 -sort_by slack -input_pins -routable_nets -file [file join $out_dir "top_setup_paths.rpt"]
report_drc -file [file join $out_dir "drc.rpt"]

set ramb36_cnt [llength [get_cells -hierarchical -filter {REF_NAME == RAMB36E1}]]
set ramb18_cnt [llength [get_cells -hierarchical -filter {REF_NAME == RAMB18E1}]]
set dsp_cnt    [llength [get_cells -hierarchical -filter {REF_NAME == DSP48E1}]]

set worst_setup [get_timing_paths -delay_type max -max_paths 1]
set worst_hold  [get_timing_paths -delay_type min -max_paths 1]
set wns [get_property SLACK $worst_setup]
set whs [get_property SLACK $worst_hold]
set failing_setup [llength [get_timing_paths -delay_type max -max_paths 1000 -slack_lesser_than 0.000]]
set failing_hold  [llength [get_timing_paths -delay_type min -max_paths 1000 -slack_lesser_than 0.000]]

puts "=== GATE CHECK ==="
puts "  RAMB36E1 count: ${ramb36_cnt}"
puts "  RAMB18E1 count: ${ramb18_cnt}"
puts "  DSP48E1  count: ${dsp_cnt}"
puts "  WNS: ${wns} ns (failing paths: ${failing_setup})"
puts "  WHS: ${whs} ns (failing paths: ${failing_hold})"

set fh [open [file join $out_dir "gate_summary.txt"] "w"]
puts $fh "RAMB36E1=$ramb36_cnt"
puts $fh "RAMB18E1=$ramb18_cnt"
puts $fh "DSP48E1=$dsp_cnt"
puts $fh "WNS=$wns"
puts $fh "WHS=$whs"
puts $fh "FAILING_SETUP=$failing_setup"
puts $fh "FAILING_HOLD=$failing_hold"

set gate_ok 1
if {$wns < 0.0 || $whs < 0.0 || $failing_setup > 0 || $failing_hold > 0} {
    puts "GATE FAILED: Timing not met!"
    puts $fh "GATE=FAIL_TIMING"
    set gate_ok 0
}
if {$ramb36_cnt < 24 || $ramb18_cnt < 56 || $dsp_cnt < 80} {
    puts "GATE FAILED: Unexpected BRAM/DSP pruning detected!"
    puts $fh "GATE=FAIL_PRUNED"
    set gate_ok 0
}
if {$gate_ok == 0} {
    close $fh
    close_design
    close_project
    exit 2
}

puts $fh "GATE=PASS"
close $fh
close_design

puts "=== STEP 5: Gate PASSED — Generating bitstream & exporting .xsa ==="
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
set bit_status [get_property STATUS [get_runs impl_1]]
puts "BITSTREAM STATUS: ${bit_status}"
if {[string match "*ERROR*" $bit_status] || [string match "*Failed*" $bit_status]} {
    puts "ERROR: write_bitstream failed!"
    exit 3
}

open_run impl_1
set xsa_path [file join $proj_dir "design_1_wrapper.xsa"]
write_hw_platform -fixed -include_bit -force -file $xsa_path
puts "=== EXPORTED XSA: ${xsa_path} ==="
close_design
close_project
exit 0
