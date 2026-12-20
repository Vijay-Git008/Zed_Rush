connect
targets -set -nocase -filter {name =~ "APU*"}
configparams force-mem-access 1
dow -data "C:/adas_vitis_ws/synth_lane_320x240.bin" 0x01000000
mwr 0x01500000 0x00000000
mwr 0x41200000 0x0
mwr 0x43000000 0x4
mwr 0x43000030 0x4
after 20
targets -set -nocase -filter {name =~ "ARM Cortex-A9 MPCore #0*"}
rst -processor
dow "C:/adas_vitis_ws/bench.elf"
bpadd -addr &exit
con
after 3000
puts "=== BENCH CPU STATE ==="
puts [targets]
bpremove -all
targets -set -nocase -filter {name =~ "APU*"}
set w [mrd -value 0x01500000 13]
puts "RAW_STATS: $w"
disconnect
exit
