import os
import numpy as np
from PIL import Image
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

W, H = 320, 240
HI_TH, LO_TH = 80, 40

PKG = r"C:\Users\Vijay Aditiya M V\Adas_2\ppt_package"
S1_DIR = os.path.join(PKG, "slide1_visual")
GM_DIR = os.path.join(PKG, "slide3_golden_model")
MEM_DIR = os.path.join(GM_DIR, "mem")
os.makedirs(MEM_DIR, exist_ok=True)

orig = np.fromfile(r"C:\adas_vitis_ws\synth_lane_320x240.bin", dtype=np.uint8).reshape((H, W))
hw_edge = np.fromfile(r"C:\adas_vitis_ws\hw_edge_out.bin", dtype=np.uint8).reshape((H, W))
hw_ovl = np.fromfile(r"C:\adas_vitis_ws\hw_overlay_out.bin", dtype=np.uint8).reshape((H, W))

# ---- Bit-exact Python Golden Model matching RTL M1-M3 ----
def gaussian3x3(img):
    p = np.pad(img.astype(np.int32), 1, mode="edge")
    s0 = p[0:H, 0:W] + 2*p[1:H+1, 0:W] + p[2:H+2, 0:W]
    s1 = p[0:H, 1:W+1] + 2*p[1:H+1, 1:W+1] + p[2:H+2, 1:W+1]
    s2 = p[0:H, 2:W+2] + 2*p[1:H+1, 2:W+2] + p[2:H+2, 2:W+2]
    return ((s0 + 2*s1 + s2) >> 4).astype(np.uint8)

def sobel3x3(img):
    p = np.pad(img.astype(np.int32), 1, mode="edge")
    pos_x = p[0:H, 2:W+2] + 2*p[1:H+1, 2:W+2] + p[2:H+2, 2:W+2]
    neg_x = p[0:H, 0:W] + 2*p[1:H+1, 0:W] + p[2:H+2, 0:W]
    pos_y = p[2:H+2, 0:W] + 2*p[2:H+2, 1:W+1] + p[2:H+2, 2:W+2]
    neg_y = p[0:H, 0:W] + 2*p[0:H, 1:W+1] + p[0:H, 2:W+2]
    gx = pos_x - neg_x
    gy = pos_y - neg_y
    ax, ay = np.abs(gx), np.abs(gy)
    mag = np.minimum((ax + ay) >> 2, 255).astype(np.uint8)
    d0 = (ay * 8) <= (ax * 3)
    d2 = (ay * 2) >= (ax * 5)
    same = (gx < 0) == (gy < 0)
    direction = np.where(d0, 0, np.where(d2, 2, np.where(same, 1, 3))).astype(np.uint8)
    packed = ((direction.astype(np.uint16) << 8) | mag.astype(np.uint16))
    return mag, direction, packed

def nms3x3(mag, direction):
    p = np.pad(mag.astype(np.int32), 1, mode="constant", constant_values=0)
    ul, up, ur = p[0:H, 0:W], p[0:H, 1:W+1], p[0:H, 2:W+2]
    lf, c,  rt = p[1:H+1, 0:W], p[1:H+1, 1:W+1], p[1:H+1, 2:W+2]
    dl, dn, dr = p[2:H+2, 0:W], p[2:H+2, 1:W+1], p[2:H+2, 2:W+2]
    k0 = (c > lf) & (c >= rt)
    k1 = (c > ul) & (c >= dr)
    k2 = (c > up) & (c >= dn)
    k3 = (c > ur) & (c >= dl)
    keep = np.where(direction == 0, k0, np.where(direction == 1, k1, np.where(direction == 2, k2, k3)))
    return np.where(keep, c, 0).astype(np.uint8)

def hysteresis3x3(nms_img):
    p = np.pad(nms_img.astype(np.int32), 1, mode="constant", constant_values=0)
    strong = p >= HI_TH
    nb_strong = (
        strong[0:H, 0:W] | strong[0:H, 1:W+1] | strong[0:H, 2:W+2] |
        strong[1:H+1, 0:W] | strong[1:H+1, 2:W+2] |
        strong[2:H+2, 0:W] | strong[2:H+2, 1:W+1] | strong[2:H+2, 2:W+2]
    )
    c_strong = nms_img >= HI_TH
    c_weak = (nms_img >= LO_TH) & (~c_strong)
    return (c_strong | (c_weak & nb_strong)).astype(np.uint8)

g = gaussian3x3(orig)
mag, direction, sob_packed = sobel3x3(g)
nms_out = nms3x3(mag, direction)
hyst_out = hysteresis3x3(nms_out)

# Write .mem files for all 5 existing XSim testbenches!
def write_mem(path, arr, width_hex):
    with open(path, "w") as f:
        for v in arr.flatten():
            f.write(f"{int(v):0{width_hex}x}\n")

write_mem(os.path.join(MEM_DIR, "f0_in.mem"), orig, 2)
write_mem(os.path.join(MEM_DIR, "f0_gauss.mem"), g, 2)
write_mem(os.path.join(MEM_DIR, "f0_sobel.mem"), sob_packed, 4)
write_mem(os.path.join(MEM_DIR, "f0_nms.mem"), nms_out, 2)
write_mem(os.path.join(MEM_DIR, "f0_hyst.mem"), hyst_out, 2)

# Compare Python Golden Model M1-M3 directly against REAL PHYSICAL ZEDBOARD SILICON!
diff_mask = (hyst_out != hw_edge)
mismatches = int(np.sum(diff_mask))
total_px = W * H
pct_match = 100.0 * (total_px - mismatches) / total_px

summary = (
    f"Golden Model vs Physical ZedBoard Silicon (M1->M2->M3->M4 pass-through)\n"
    f"=====================================================================\n"
    f"Frame size          : {W} x {H} = {total_px} pixels\n"
    f"Golden edge pixels  : {int(np.sum(hyst_out != 0))}\n"
    f"ZedBoard edge pixels: {int(np.sum(hw_edge != 0))}\n"
    f"Bit-exact matches   : {total_px - mismatches} / {total_px} ({pct_match:.4f}%)\n"
    f"Mismatches          : {mismatches}\n"
    f"ZedBoard overlay 0xFF pixels: {int(np.sum(hw_ovl == 0xFF))} (expected 120 rows x 2 lines x 2 px = 480)\n"
    f"Result              : {'PASS (100% BIT-EXACT ON REAL SILICON!)' if mismatches == 0 else 'DIFF'}\n"
)
print(summary)
with open(os.path.join(GM_DIR, "golden_vs_fpga_summary.txt"), "w") as f:
    f.write(summary)

# ---- Render Slide 1 PNGs ----
Image.fromarray(orig, mode="L").save(os.path.join(S1_DIR, "01_input_frame_320x240.png"))
Image.fromarray((hw_edge * 255).astype(np.uint8), mode="L").save(os.path.join(S1_DIR, "02_fpga_edge_map_320x240.png"))
Image.fromarray(hw_ovl, mode="L").save(os.path.join(S1_DIR, "03_fpga_lane_overlay_320x240.png"))

# Color-highlighted overlay (0xFF FPGA-drawn lane pixels highlighted green for slide readability)
ovl_rgb = np.stack([hw_ovl, hw_ovl, hw_ovl], axis=-1)
lane_mask = (hw_ovl == 0xFF)
ovl_rgb[lane_mask] = [0, 255, 100]
Image.fromarray(ovl_rgb, mode="RGB").save(os.path.join(S1_DIR, "03b_fpga_lane_overlay_highlighted.png"))

fig, axes = plt.subplots(1, 3, figsize=(13.5, 4.2), facecolor="#0F172A")
panels = [
    (orig, "gray", "Input Frame (320×240, 8-bit Gray)\nDDR3 → VDMA MM2S"),
    ((hw_edge * 255).astype(np.uint8), "gray", f"FPGA Edge Map (M1→M2→M3→M4)\n{int(np.sum(hw_edge != 0))} edges | {pct_match:.2f}% match vs Golden"),
    (ovl_rgb, None, "FPGA Lane Overlay (M5 → S2MM)\n480 px (2 px wide) | Offset = −2 px"),
]
for ax, (im, cmap, title) in zip(axes, panels):
    ax.imshow(im, cmap=cmap, vmin=0, vmax=255 if cmap else None)
    ax.set_title(title, color="white", fontsize=11, pad=10, fontweight="bold")
    ax.axis("off")
plt.suptitle("Real Physical ZedBoard (XC7Z020) Hardware Output — Two-Pass ADAS Pipeline @ 100 MHz",
             color="#38BDF8", fontsize=13, fontweight="bold", y=0.98)
plt.tight_layout(rect=[0, 0, 1, 0.92])
plt.savefig(os.path.join(S1_DIR, "04_side_by_side_silicon_result.png"), dpi=200, facecolor="#0F172A")
plt.close(fig)
print("Saved Slide 1 PNGs and .mem files successfully.")
