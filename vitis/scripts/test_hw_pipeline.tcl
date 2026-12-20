connect
# Ensure FPGA configured + PS7 initialized
targets -set -filter {name =~ "*xc7z020*"}
puts "FPGA STATE: [fpga -state]"
targets -set -nocase -filter {name =~ "APU*"}
configparams force-mem-access 1

# Reset GPIO mode_overlay_replay=0
mwr 0x41200004 0x0
mwr 0x4120000C 0x3FFF
mwr 0x41200000 0x0

# Zero output buffers (first 76800 bytes) via fast fill, or load synthetic input
puts "=== Loading 320x240 synthetic lane frame into DDR3 @ 0x01000000 ==="
dow -data "C:/adas_vitis_ws/synth_lane_320x240.bin" 0x01000000

# Clear marker words in edge_buf & out_buf so we prove VDMA actually overwrote DDR3
mwr 0x01100000 0xDEADBEEF
mwr 0x01200000 0xCAFEBABE

# Soft-reset VDMA MM2S (0x00) and S2MM (0x30)
mwr 0x43000000 0x00000004
mwr 0x43000030 0x00000004
after 50

# PASS 1: S2MM -> 0x01100000 (edge map), MM2S <- 0x01000000 (input frame)
# DMACR = (1 << 16) | 0x00000001 (FrmCnt=1, RS=1, direct register mode)
# Clear SR error/irq bits first
mwr 0x43000004 0xFFFFFFFF
mwr 0x43000034 0xFFFFFFFF

# Configure S2MM (write channel, offset 0x30+)
mwr 0x43000030 0x00011001
mwr 0x430000AC 0x01100000
mwr 0x430000B0 0x01100000
mwr 0x430000B4 0x01100000
mwr 0x430000A8 320
mwr 0x430000A4 320
mwr 0x430000A0 240

# Configure MM2S (read channel, offset 0x00+)
mwr 0x43000000 0x00011001
mwr 0x4300005C 0x01000000
mwr 0x43000060 0x01000000
mwr 0x43000064 0x01000000
mwr 0x43000058 320
mwr 0x43000054 320
mwr 0x43000050 240

after 200
puts "=== PASS 1 STATUS ==="
puts [format "MM2S SR: 0x%08X" [mrd -value 0x43000004]]
puts [format "S2MM SR: 0x%08X" [mrd -value 0x43000034]]
puts [format "GPIO CH2 (M4 done/busy/warn/off): 0x%08X" [mrd -value 0x41200008]]
puts [format "edge_buf[0..3]: 0x%08X" [mrd -value 0x01100000]]

# Dump edge_buf (76800 bytes = 19200 words)
mrd -bin -file "C:/adas_vitis_ws/hw_edge_out.bin" 0x01100000 19200

# Stop MM2S & S2MM before Pass 2
mwr 0x43000000 0x00000000
mwr 0x43000030 0x00000000
after 10
mwr 0x43000034 0xFFFFFFFF

# PASS 2: S2MM -> 0x01200000 (overlay), then toggle mode_overlay_replay 0->1
mwr 0x43000030 0x00011001
mwr 0x430000AC 0x01200000
mwr 0x430000B0 0x01200000
mwr 0x430000B4 0x01200000
mwr 0x430000A8 320
mwr 0x430000A4 320
mwr 0x430000A0 240
after 10

# Trigger single-shot zero-offset gray_fb replay -> M5 -> S2MM
mwr 0x41200000 0x1
after 200
puts "=== PASS 2 STATUS ==="
puts [format "S2MM SR: 0x%08X" [mrd -value 0x43000034]]
puts [format "GPIO CH2 (final status): 0x%08X" [mrd -value 0x41200008]]
puts [format "out_buf[0..3]: 0x%08X" [mrd -value 0x01200000]]

# Dump out_buf (76800 bytes = 19200 words)
mrd -bin -file "C:/adas_vitis_ws/hw_overlay_out.bin" 0x01200000 19200

# Restore mode_overlay_replay = 0
mwr 0x41200000 0x0
puts [format "GPIO CH2 (after restore 0): 0x%08X" [mrd -value 0x41200008]]

disconnect
exit
