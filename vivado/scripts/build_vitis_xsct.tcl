set proj_dir [pwd]
set ws_dir   [file join $proj_dir "vitis_classic_ws"]
set xsa_path [file join $proj_dir "design_1_wrapper.xsa"]
file mkdir $ws_dir

puts "=== Setting XSCT workspace: $ws_dir ==="
setws $ws_dir

puts "=== Creating platform adas_platform from $xsa_path ==="
platform create -name adas_platform -hw $xsa_path -os standalone -proc ps7_cortexa9_0 -no-boot-bsp
platform active adas_platform
bsp setlib -name xilffs
bsp write
bsp reload
platform generate
puts "=== PLATFORM GENERATED SUCCESSFULLY ==="
exit 0
