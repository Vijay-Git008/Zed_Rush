connect
puts "=== 1. TARGETS ==="
puts [targets]

puts "=== 2. PROGRAMMING VERIFIED FINAL BITSTREAM ==="
targets -set -filter {name =~ "*xc7z020*"}
fpga -file "C:/adas_vitis_ws/ws/gpio_test/_ide/bitstream/design_1_wrapper.bit"
after 300
puts "FPGA STATE: [fpga -state]"

puts "=== 3. PS7 INIT & POST CONFIG ==="
targets -set -nocase -filter {name =~ "APU*"}
rst -system
after 500
targets -set -filter {name =~ "*xc7z020*"}
if {[string match "*not configured*" [fpga -state]]} {
    puts "Re-configuring PL after rst -system..."
    fpga -file "C:/adas_vitis_ws/ws/gpio_test/_ide/bitstream/design_1_wrapper.bit"
    after 300
}
puts "FPGA STATE (post-reset): [fpga -state]"
targets -set -nocase -filter {name =~ "APU*"}
source "C:/adas_vitis_ws/ws/gpio_test/_ide/psinit/ps7_init.tcl"
ps7_init
ps7_post_config
configparams force-mem-access 1

puts "=== 4. DIRECT AXI PERIPHERAL PROBE (GPIO & VDMA) ==="
puts "Before write - GPIO CH1 DATA (0x41200000): [mrd -value 0x41200000]"
puts "Before write - GPIO CH2 DATA (0x41200008): [mrd -value 0x41200008]"
puts "VDMA MM2S DMACR (0x43000000): [mrd -value 0x43000000]"
puts "VDMA S2MM DMACR (0x43000030): [mrd -value 0x43000030]"
mwr 0x41200004 0x0
mwr 0x4120000C 0x3FFF
mwr 0x41200000 0x1
after 10
puts "Toggle CH1=1 - GPIO CH1 (0x41200000): [mrd -value 0x41200000]"
puts "Toggle CH1=1 - GPIO CH2 (0x41200008): [mrd -value 0x41200008]"
mwr 0x41200000 0x0
after 10
puts "Toggle CH1=0 - GPIO CH1 (0x41200000): [mrd -value 0x41200000]"
puts "Toggle CH1=0 - GPIO CH2 (0x41200008): [mrd -value 0x41200008]"

puts "=== 5. DOWNLOAD & RUN gpio_test.elf ON ps7_cortexa9_0 ==="
targets -set -nocase -filter {name =~ "ARM Cortex-A9 MPCore #0*"}
rst -processor
dow "C:/adas_vitis_ws/ws/gpio_test/build/gpio_test.elf"
bpadd -addr &exit
con
after 2000
puts "=== 6. POST-RUN CPU STATE ==="
puts [targets]
puts "Registers (pc, r0, lr):"
puts [rrd pc]
puts [rrd r0]
puts [rrd lr]
bpremove -all
puts "=== DONE ==="
disconnect
exit
