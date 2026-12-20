# Zed_Rush — Real-Time ADAS Lane Perception Pipeline on Zynq-7000 (ZedBoard)

Hardware/software co-design of a two-pass **320×240 8-bit grayscale ADAS lane perception pipeline** (Gaussian → Sobel → NMS → Hysteresis → Hough Lane Detector → Lane Overlay & Departure Warning) targeting the **Digilent ZedBoard (`xc7z020clg484-1`)** using **Vivado 2024.2** and **Vitis 2024.2**.

> **Note:** Legacy early standalone Verilog prototypes remain at the repository root for commit-history continuity. The final integrated, timing-closed Zynq-7000 hardware, Vitis software, bitstream, XSA, reports, and presentation evidence live in the subdirectories below.

---

## Repository Structure

| Directory | Contents |
|---|---|
| `rtl/` | Final timing-closed Verilog RTL: `adas_pipeline_top.v`, `win3x3.v`, `gaussian3x3.v`, `sobel3x3.v`, `nms3x3.v`, `hysteresis3x3.v`, `canny_front_end.v`, `m4_hough_accum_bank.v`, `m4_hough_lane_detector.v`, `m5_lane_overlay.v` |
| `tb/` | Verilog testbenches (`gaussian3x3_tb.v`, `sobel3x3_tb.v`, `nms3x3_tb.v`, `hysteresis3x3_tb.v`, `canny_front_end_tb.v`, `tb_m4_hough_lane_detector.v`, `tb_m5_lane_overlay.v`, `tb_replay_check.v`, `tb_vcd_m1_m5.v`) |
| `vivado/` | `Adas_2.xpr`, `design_1_wrapper.v`, `constrs/timing_100mhz.xdc`, `bd/` (`design_1.bd`, `.bda`, `.xci`), and Tcl/Python build scripts |
| `vitis/` | Bare-metal C apps (`src/gpio_test.c`, `src/adas_pipeline_app.c`, `src/zedboard_baremetal_bench.c`), XSDB/Vitis scripts (`scripts/`), and silicon test binaries (`data/`) |
| `bitstream/` | Final timing-closed `design_1_wrapper.bit` and `design_1_wrapper.xsa` |
| `reports/` | Full SoC and un-pruned OOC utilization, timing summary, DRC reports, `gate_summary.txt`, and `timing_loop_log.md` |
| `ppt_package/` | Slide 1–6 submission evidence: ZedBoard silicon PNGs, PS–PL block diagram, XSim VCD waveform PNGs, Python golden model + `.mem` vectors + XSim logs, benchmark chart, and optimisation proof |

---

## Verified Hardware Summary (`design_1_wrapper`, 100 MHz `FCLK_CLK0`)

| Metric | Value |
|---|---|
| Target / Tool | `xc7z020clg484-1` (Digilent ZedBoard) / Vivado & Vitis **2024.2** |
| Control / Data Plane | `axi_vdma_0` (`6.3`, MM2S+S2MM, 64-bit AXI4 HP0 `0x0000_0000–0x1FFF_FFFF`), AXI4-Lite GP0 (`0x4300_0000` VDMA, `0x4120_0000` dual-ch `axi_gpio_0`) |
| Timing (Full SoC) | **`WNS = +0.440 ns`**, `TNS = 0.000 ns` (`0` failing setup), **`WHS = +0.017 ns`**, `0` failing hold (`GATE=PASS`) |
| Timing (OOC `adas_pipeline_top`) | **`WNS = +0.990 ns`**, `TNS = 0.000 ns`, `WHS = +0.138 ns` |
| Block RAM | **56 / 140 tiles (40.00%)** — `26 RAMB36E1` + `60 RAMB18E1` (52 Hough banks + Canny line buffers + 75 KB `gray_fb` BRAM) |
| DSP48E1 | **89 / 220 (40.45%)** — Hough `rho` pipelines + coord FSM + M5 Q18 overlay accumulator |
| DRC Errors | `0` |

### Key RTL Optimisations
- **L1 gradient magnitude** & **4-sector shift-add direction** (`rtl/sobel3x3.v`) — 0 DSP48, no `sqrt` or `atan2`.
- **Separable Gaussian `/16` shift** (`rtl/gaussian3x3.v`) — 0 DSP48.
- **Single-pass 3×3 hysteresis** (`HI=80, LO=40`, `rtl/hysteresis3x3.v`).
- **52 decoupled SDP BRAM Hough banks** (`rtl/m4_hough_accum_bank.v`) — 0 LUTRAM in Hough.
- **Exact Bresenham ROI tracker + 3-stage `rho` DSP pipeline + shared 4-stage coord FSM** (`rtl/m4_hough_lane_detector.v`) — closed `-19.721 ns` → `+0.990 ns` OOC.
- **Q18 fixed-point row accumulator** (`INV_ROW_SPAN_Q18 = 20'sd2204`, `rtl/m5_lane_overlay.v`) — eliminated combinational `/119` divider.
- **One-frame `gray_fb` replay & sticky completion flags** (`rtl/adas_pipeline_top.v`) — Pass 2 replays original grayscale from BRAM with zero pixel shift.

---

## Verification & Benchmark Status

- **Physical ZedBoard Silicon (M1–M4 pass-through vs Python Golden Model):**
  - **76,800 / 76,800 (100.0000%) bit-exact match** (`0` mismatches, `872` edge pixels)
  - Overlay output: **480 exact `0xFF` pixels** (`120 rows × 2 lines × 2 px`)
- **XSim Captured Logs (`ppt_package/slide3_golden_model/xsim_pass_fail_logs/`):**
  - `tb_m4_hough_lane_detector`: PASS
  - `tb_m5_lane_overlay`: PASS (incl. `departure_offset == -10'sd1`)
  - `tb_replay_check`: PASS
  - `vcd_capture`: PASS (generated VCD waveforms in `ppt_package/slide3_waveforms/`)
- **Performance (`320×240`, 2 passes @ 100 MHz PL):**
  - Deterministic PL compute budget: **~156,882 cycles (`1.569 ms` → `~637 FPS` ceiling)** vs `16.667 ms` (60 FPS target)
  - Live XSDB/JTAG-driven wall-time (dominated by JTAG `mwr`/`mrd` polling overhead): Pass 1 `12.939 ms`, Pass 2 `13.666 ms`, Total `36.656 ms`

### Pending / Open Items
1. **Bare-metal 50-frame ARM `XTime_GetTime()` benchmark:** `vitis/src/zedboard_baremetal_bench.c` and `vitis/scripts/run_bench.tcl` are ready; pending USB-JTAG reconnection.
2. **Standalone M1–M3 320×240 `.mem` XSim logs:** Reference `.mem` vectors are included in `ppt_package/slide3_golden_model/mem/`; standalone batch logs were not yet captured due to antivirus quarantine of local `.bat` wrappers (`xelab.bat`, `xsim.bat`, `elaborate.bat`).
3. **Real road SD-card dataset & visual UART check:** Insert a FAT32 SD card with `FRAMES/FRAME001.RAW` + `RESULTS/` and confirm `gpio_test` UART text on `COM6` (`115200 8N1`).
