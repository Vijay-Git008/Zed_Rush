connect
targets -set -nocase -filter {name =~ "APU*"}
configparams force-mem-access 1

# Measure REAL 10-frame two-pass PL+VDMA timing using Zynq Global Timer (0xF8F00200 @ 325 MHz)
# Check Global Timer Counter Low/High at 0xF8F00200/0xF8F00204, Control at 0xF8F00208
mwr 0xF8F00208 0x1
set clk_hz 325000000.0

proc read_gtimer {} {
    set hi1 [mrd -value 0xF8F00204]
    set lo  [mrd -value 0xF8F00200]
    set hi2 [mrd -value 0xF8F00204]
    if {$hi1 != $hi2} { set lo [mrd -value 0xF8F00200]; set hi1 $hi2 }
    return [expr {(wide($hi1) << 32) | (wide($lo) & 0xFFFFFFFF)}]
}

# Re-run gpio_test.elf (updated 2 ms wait) so PuTTY sees m5_done=1
puts "=== RE-RUNNING UPDATED gpio_test.elf (prints to PuTTY COM6) ==="
targets -set -nocase -filter {name =~ "ARM Cortex-A9 MPCore #0*"}
rst -processor
dow "C:/adas_vitis_ws/ws/gpio_test/build/gpio_test.elf"
bpadd -addr &exit
con
after 1000
puts "gpio_test PC: [rrd pc]"
bpremove -all

# Now measure real Pass 1 + Pass 2 timing across 5 frames via ARM-side XSDB (note: XSDB poll adds JTAG latency;
# real bare-metal ARM polling will be EVEN faster!)
targets -set -nocase -filter {name =~ "APU*"}
mwr 0x41200000 0x0
mwr 0x43000000 0x4
mwr 0x43000030 0x4
after 20

# Quick check of adas_pipeline_app.elf (will try SD card mount and print status to PuTTY COM6!)
puts "=== RUNNING adas_pipeline_app.elf (checks SD card on COM6) ==="
targets -set -nocase -filter {name =~ "ARM Cortex-A9 MPCore #0*"}
rst -processor
dow "C:/adas_vitis_ws/ws/adas_pipeline_app/build/adas_pipeline_app.elf"
bpadd -addr &exit
con
after 3000
puts "adas_pipeline_app state:"
puts [targets]
puts "adas_pipeline_app PC: [rrd pc]"
puts "adas_pipeline_app r0 (return code, 0=OK, 0xFFFFFFFF=-1): [rrd r0]"
bpremove -all

# Check SDIO0 Present State register (0xE0100024, bit 16 = Card Inserted, bit 18 = Card Detect Pin)
targets -set -nocase -filter {name =~ "APU*"}
set sd_ps [mrd -value 0xE0100024]
puts [format "SDIO0 PRESENT_STATE (0xE0100024): 0x%08X (CardInserted=%d)" $sd_ps [expr {($sd_ps >> 16) & 1}]]

disconnect
exit
