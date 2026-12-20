connect
targets -set -filter {name =~ "*xc7z020*"}
puts "=== FPGA STATE ==="
puts [fpga -state]
puts "=== CONFIG STATUS ==="
puts [fpga -config-status]
disconnect
exit
