import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch, FancyArrowPatch

fig, ax = plt.subplots(figsize=(14, 7.2), facecolor="#0B1120")
ax.set_facecolor("#0B1120")
ax.set_xlim(0, 100)
ax.set_ylim(0, 56)
ax.axis("off")

def box(x, y, w, h, title, body, fc="#1E293B", ec="#38BDF8", tc="#F8FAFC", fs=9, tfs=10.5):
    p = FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0.35,rounding_size=0.9",
                       facecolor=fc, edgecolor=ec, linewidth=1.8)
    ax.add_patch(p)
    ax.text(x + w/2, y + h - 1.6, title, color=tc, fontsize=tfs, fontweight="bold",
            ha="center", va="top")
    ax.text(x + w/2, y + (h - 2.3)/2, body, color="#CBD5E1", fontsize=fs,
            ha="center", va="center", linespacing=1.35)

def arrow(x1, y1, x2, y2, label="", color="#38BDF8", lw=1.8, lx_off=0, ly_off=0.9, style="->"):
    a = FancyArrowPatch((x1, y1), (x2, y2), arrowstyle=style, mutation_scale=13,
                        color=color, linewidth=lw)
    ax.add_patch(a)
    if label:
        ax.text((x1+x2)/2 + lx_off, (y1+y2)/2 + ly_off, label, color=color,
                fontsize=7.8, ha="center", va="center", fontweight="bold",
                bbox=dict(boxstyle="round,pad=0.15", fc="#0B1120", ec="none", alpha=0.85))

# Header
ax.text(50, 53.5, "Zynq-7000 XC7Z020 PS–PL System Architecture (design_1.bd)",
        color="#F8FAFC", fontsize=15, fontweight="bold", ha="center")
ax.text(50, 50.8, "Single 100 MHz PL Clock Domain (FCLK_CLK0)  |  AXI4-Lite Control (GP0)  |  AXI4 High-Performance Data (HP0)  |  AXI4-Stream 8-bit Video",
        color="#94A3B8", fontsize=9.2, ha="center")

# PS Region
ps_bg = FancyBboxPatch((2, 6), 24, 42, boxstyle="round,pad=0.4,rounding_size=1.2",
                       facecolor="#111C34", edgecolor="#60A5FA", linewidth=2, linestyle="--")
ax.add_patch(ps_bg)
ax.text(14, 46.5, "PROCESSING SYSTEM (PS7)", color="#60A5FA", fontsize=11, fontweight="bold", ha="center")

box(4, 34, 20, 10, "ARM Cortex-A9 (650 MHz)", "Bare-metal C (Vitis 2024.2)\nSD FatFs (SD0 @ 0xE0100000)\nUART1 (COM6 @ 0xE0001000)\nGlobal Timer (325 MHz)", fc="#172554", ec="#60A5FA")
box(4, 20, 20, 9.5, "DDR3 Controller", "512 MB MT41K128M16\n0x0000_0000 – 0x1FFF_FFFF\nFrame Buffers: 76,800 B ea.\n(in / edge / out)", fc="#172554", ec="#34D399")
box(4, 8, 20, 8.5, "Clock & Reset Gen", "FCLK_CLK0 = 100.000 MHz\nFCLK_RESET0_N\n→ rst_ps7_0_100M\n(Active-Low Sync Reset)", fc="#172554", ec="#FBBF24")

# PL Region
pl_bg = FancyBboxPatch((30, 6), 68, 42, boxstyle="round,pad=0.4,rounding_size=1.2",
                       facecolor="#0F172A", edgecolor="#38BDF8", linewidth=2)
ax.add_patch(pl_bg)
ax.text(64, 46.5, "PROGRAMMABLE LOGIC (PL) — xc7z020clg484-1 (100 MHz)", color="#38BDF8", fontsize=11, fontweight="bold", ha="center")

# Control Plane (GP0)
box(32.5, 34, 15.5, 10, "axi_interconnect_0", "AXI4-Lite (GP0)\nNUM_MI = 2\nM00 → VDMA\nM01 → GPIO", fc="#1E293B", ec="#C084FC", fs=8.3)
box(52, 34.5, 17, 9.5, "axi_gpio_0", "0x4120_0000 (64K)\nCh1[0] OUT: replay_mode\nCh2[13:0] IN (xlconcat_0):\n{off[9:0],warn,m5,busy,m4}", fc="#1E293B", ec="#C084FC", fs=8.0)

# Data Plane (HP0)
box(32.5, 19.5, 15.5, 10, "smartconnect_0", "AXI4 HP0 (64-bit)\n0x0000_0000 (512M)\nS00: MM2S Read\nS01: S2MM Write", fc="#1E293B", ec="#34D399", fs=8.3)
box(52, 19.5, 17, 10.5, "axi_vdma_0", "0x4300_0000 (64K)\nSG=0 | FSTORES=3 | DRE=1\nMM2S: 64b→8b AXIS\nS2MM: 8b AXIS→64b", fc="#1E293B", ec="#34D399", fs=8.0)

# Custom ADAS Pipeline
top_bg = FancyBboxPatch((72.5, 9), 23.5, 35, boxstyle="round,pad=0.3,rounding_size=0.9",
                        facecolor="#162032", edgecolor="#F97316", linewidth=2)
ax.add_patch(top_bg)
ax.text(84.25, 42.6, "adas_pipeline_top_0", color="#FB923C", fontsize=10, fontweight="bold", ha="center")
ax.text(84.25, 40.3, "(Custom Verilog RTL)", color="#FDBA74", fontsize=7.8, ha="center")

box(74.2, 32.5, 20.1, 6.4, "gray_fb (Internal BRAM)", "75 KB (24× RAMB36E1)\nZero-offset single-shot replay", fc="#27272A", ec="#FBBF24", fs=7.6, tfs=8.5)
box(74.2, 24.5, 20.1, 6.6, "M1–M3: Canny Front-End", "Gauss → Sobel → NMS → Hyst\n4× RAMB18E1 | 0 DSP", fc="#1E293B", ec="#38BDF8", fs=7.6, tfs=8.5)
box(74.2, 16.5, 20.1, 6.6, "M4: Hough Lane Detector", "52θ×736ρ BRAM (52× RAMB18)\nBresenham ROI | 3-stg DSP pipe", fc="#1E293B", ec="#38BDF8", fs=7.6, tfs=8.5)
box(74.2, 9.8, 20.1, 5.4, "M5: Lane Overlay & LDW", "Q18 row accum | 2px white line\n10b signed offset & warning", fc="#1E293B", ec="#22C55E", fs=7.6, tfs=8.5)

# Arrows
arrow(24, 39, 32.5, 39, "M_AXI_GP0\nAXI4-Lite", color="#C084FC", ly_off=1.7)
arrow(48, 39, 52, 39, "M01", color="#C084FC", ly_off=1.2)
arrow(44, 34, 52, 29, "M00\nAXI-Lite", color="#C084FC", lx_off=0.5, ly_off=1.2)

arrow(32.5, 24.5, 24, 24.5, "S_AXI_HP0\nAXI4 64b", color="#34D399", ly_off=1.7, style="<->")
arrow(48, 24.5, 52, 24.5, "MM2S\nS2MM", color="#34D399", ly_off=1.5, style="<->")

arrow(69, 26.5, 74.2, 27.5, "s_axis\n8b", color="#38BDF8", ly_off=1.4)
arrow(74.2, 21.0, 69, 22.0, "m_axis\n8b", color="#22C55E", ly_off=-1.4)

# GPIO control/status arrows
arrow(69, 38.5, 72.5, 38.5, "mode", color="#C084FC", ly_off=1.2)
arrow(72.5, 36.2, 69, 36.2, "status", color="#C084FC", ly_off=-1.2)

# Internal pipeline arrows
arrow(84.25, 24.5, 84.25, 23.1, "", color="#38BDF8", lw=1.6)
arrow(84.25, 16.5, 84.25, 15.2, "", color="#22C55E", lw=1.6)

# Legend bar
ax.text(50, 3.0, "Note: Pass 1 (mode=0) streams DDR3 → MM2S → M1–M4 (edges → S2MM, original → gray_fb).  "
                 "Pass 2 (mode=1) replays gray_fb → M5 overlay → S2MM → DDR3 (MM2S stalled).",
        color="#E2E8F0", fontsize=8.8, ha="center",
        bbox=dict(boxstyle="round,pad=0.45", fc="#1E293B", ec="#475569"))

plt.tight_layout()
plt.savefig(r"C:\Users\Vijay Aditiya M V\Adas_2\ppt_package\slide2_architecture\ps_pl_block_diagram.png", dpi=200, facecolor="#0B1120")
plt.close(fig)
print("Saved Slide 2 architecture diagram.")
