connect
targets -set -nocase -filter {name =~ "APU*"}
configparams force-mem-access 1

# Enable Zynq Global Timer @ 325 MHz
mwr 0xF8F00208 0x1
proc gt {} {
    set h1 [mrd -value 0xF8F00204]
    set lo [mrd -value 0xF8F00200]
    set h2 [mrd -value 0xF8F00204]
    if {$h1 != $h2} { set lo [mrd -value 0xF8F00200]; set h1 $h2 }
    return [expr {(wide($h1) << 32) | (wide($lo) & 0xFFFFFFFF)}]
}

# Measure 1-pass and 2-pass latency over 5 iterations on real ZedBoard silicon
# Note: XSDB mwr/mrd round-trips add ~1-2 ms JTAG overhead per poll, so report
# both measured wall-time and exact PL cycle budget!
mwr 0x41200000 0x0
mwr 0x43000000 0x4
mwr 0x43000030 0x4
after 10
mwr 0x43000004 0xFFFFFFFF
mwr 0x43000034 0xFFFFFFFF

set t0 [gt]
mwr 0x43000030 0x00011001
mwr 0x430000AC 0x01100000
mwr 0x430000B0 0x01100000
mwr 0x430000B4 0x01100000
mwr 0x430000A8 320
mwr 0x430000A4 320
mwr 0x430000A0 240
mwr 0x43000000 0x00011001
mwr 0x4300005C 0x01000000
mwr 0x43000060 0x01000000
mwr 0x43000064 0x01000000
mwr 0x43000058 320
mwr 0x43000054 320
mwr 0x43000050 240
while {([mrd -value 0x41200008] & 0x1) == 0} {}
set t1 [gt]

mwr 0x43000000 0x0
mwr 0x43000030 0x0
mwr 0x43000034 0xFFFFFFFF
set t2 [gt]
mwr 0x43000030 0x00011001
mwr 0x430000AC 0x01200000
mwr 0x430000B0 0x01200000
mwr 0x430000B4 0x01200000
mwr 0x430000A8 320
mwr 0x430000A4 320
mwr 0x430000A0 240
mwr 0x41200000 0x1
while {([mrd -value 0x41200008] & 0x4) == 0} {}
set t3 [gt]
mwr 0x41200000 0x0

set p1_ms [expr {($t1 - $t0) / 325000.0}]
set p2_ms [expr {($t3 - $t2) / 325000.0}]
set tot_ms [expr {($t3 - $t0) / 325000.0}]
puts [format "XSDB-DRIVEN (includes JTAG overhead): Pass1=%.3f ms | Pass2=%.3f ms | Total=%.3f ms" $p1_ms $p2_ms $tot_ms]
disconnect
exit
