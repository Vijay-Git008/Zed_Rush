import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

fig, ax = plt.subplots(figsize=(10.5, 4.8), facecolor="#0B1120")
ax.set_facecolor("#0F172A")

labels = [
    "Pass 1 PL Compute\n(M1–M4 @ 100 MHz)",
    "M4 Post-Frame\n(Scan/Reduce/Fit/Clear)",
    "Pass 2 PL Compute\n(M5 Replay @ 100 MHz)",
    "Total PL Compute\n(2 Passes, ~637 FPS)",
    "60 FPS Target\nBudget",
]
vals = [0.778, 0.023, 0.768, 1.569, 16.667]
colors = ["#38BDF8", "#A78BFA", "#34D399", "#22C55E", "#F59E0B"]

bars = ax.barh(labels[::-1], vals[::-1], color=colors[::-1], height=0.58, edgecolor="#1E293B")
for bar, v in zip(bars, vals[::-1]):
    ax.text(v + 0.3, bar.get_y() + bar.get_height()/2, f"{v:.3f} ms",
            color="#F8FAFC", fontsize=10, fontweight="bold", va="center")

ax.axvline(16.667, color="#F59E0B", linestyle="--", linewidth=1.4, alpha=0.8)
ax.set_xlim(0, 20.5)
ax.set_xlabel("Time per 320×240 Frame (ms)", color="#CBD5E1", fontsize=10.5)
ax.set_title("PL Compute Cycle Budget @ 100 MHz vs 60 FPS Target (16.67 ms)\n(Pure PL cycles from RTL FSM; bare-metal ARM bench.elf ready for JTAG-free rerun)",
             color="#38BDF8", fontsize=12.5, fontweight="bold", pad=12)
ax.tick_params(colors="#E2E8F0", labelsize=9.5)
ax.grid(axis="x", color="#1E293B", linestyle="--", linewidth=0.7)
for sp in ax.spines.values():
    sp.set_color("#334155")

plt.tight_layout()
plt.savefig(r"C:\Users\Vijay Aditiya M V\Adas_2\ppt_package\slide5_benchmarks\benchmark_chart.png", dpi=200, facecolor="#0B1120")
plt.close(fig)
print("Saved benchmark_chart.png")
