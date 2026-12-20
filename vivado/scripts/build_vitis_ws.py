import os
import shutil
import vitis

proj_dir = r"C:\Users\VIJAYA~1\Adas_2"
ws_dir   = os.path.join(proj_dir, "vitis_ws")
xsa_path = os.path.join(proj_dir, "design_1_wrapper.xsa")

os.makedirs(ws_dir, exist_ok=True)
plat_name = "adas_platform"
plat_dir = os.path.join(ws_dir, plat_name)
if os.path.exists(plat_dir):
    shutil.rmtree(plat_dir, ignore_errors=True)

print(f"=== Creating Vitis 2024.2 workspace (8.3 path): {ws_dir} ===")
print(f"=== Using XSA: {xsa_path} ===")

client = vitis.create_client()
client.set_workspace(path=ws_dir)

platform = client.create_platform_component(
    name=plat_name,
    hw_design=xsa_path,
    os="standalone",
    cpu="ps7_cortexa9_0",
    domain_name="standalone_ps7_cortexa9_0",
)

print("=== Adding xilffs library for SD card FatFs ===")
domain = platform.get_domain(name="standalone_ps7_cortexa9_0")
domain.set_lib(lib_name="xilffs")

print("=== Building platform ===")
status = platform.build()
print(f"=== Platform build status: {status} ===")

vitis.dispose()
print("=== DONE: Platform created and built ===")
