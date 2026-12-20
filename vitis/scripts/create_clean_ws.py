import os
import shutil
import vitis

base_dir = r"C:\adas_vitis_ws"
ws_dir   = os.path.join(base_dir, "ws")
xsa_path = os.path.join(base_dir, "design_1_wrapper.xsa")
gpio_src = os.path.join(base_dir, "gpio_test.c")
adas_src = os.path.join(base_dir, "adas_pipeline_app.c")

if os.path.exists(ws_dir):
    shutil.rmtree(ws_dir, ignore_errors=True)
os.makedirs(ws_dir, exist_ok=True)

client = vitis.create_client()
client.set_workspace(path=ws_dir)

plat_name = "adas_platform"
print("=== Creating adas_platform ===")
platform = client.create_platform_component(
    name=plat_name,
    hw_design=xsa_path,
    os="standalone",
    cpu="ps7_cortexa9_0",
    domain_name="standalone_ps7_cortexa9_0",
)

print("=== Enabling xilffs library ===")
domain = platform.get_domain(name="standalone_ps7_cortexa9_0")
domain.set_lib(lib_name="xilffs")

print("=== Building adas_platform ===")
plat_status = platform.build()
print(f"PLATFORM_BUILD_STATUS={plat_status}")

xpfm = os.path.join(ws_dir, plat_name, "export", plat_name, f"{plat_name}.xpfm")

def build_app(name, src_file):
    print(f"=== Creating app {name} ===")
    app = client.create_app_component(
        name=name,
        platform=xpfm,
        domain="standalone_ps7_cortexa9_0",
        template="empty_application",
    )
    app_dir = os.path.join(ws_dir, name)
    src_dst = os.path.join(app_dir, "src", os.path.basename(src_file))
    shutil.copy2(src_file, src_dst)
    # In Vitis 2024.2 CMake, re-scan sources via import_files or update UserConfig.cmake
    app.import_files(from_loc=os.path.dirname(src_file), files=[os.path.basename(src_file)], dest_dir_in_cmp="src")
    print(f"=== Building app {name} ===")
    st = app.build()
    print(f"APP_{name}_BUILD_STATUS={st}")
    return st

st1 = build_app("gpio_test", gpio_src)
st2 = build_app("adas_pipeline_app", adas_src)

vitis.dispose()
print(f"=== SUMMARY: platform={plat_status} gpio_test={st1} adas_pipeline_app={st2} ===")
