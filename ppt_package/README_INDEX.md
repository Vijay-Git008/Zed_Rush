# PPT Evidence Package — File Index (`Adas_2\ppt_package`)

Every file maps directly to your slide checklist:

| Slide | Folder | Ready Files | Notes |
|---|---|---|---|
| **Slide 1 (Visual)** | `slide1_visual/` | `01_input_frame_320x240.png`, `02_fpga_edge_map_320x240.png`, `03_fpga_lane_overlay_320x240.png`, `03b_fpga_lane_overlay_highlighted.png`, **`04_side_by_side_silicon_result.png`** | Captured directly from **physical ZedBoard silicon** (`hw_edge_out.bin`, `hw_overlay_out.bin`)! |
| **Slide 2 (Architecture)** | `slide2_architecture/` | **`ps_pl_block_diagram.png`**, `address_editor_and_ip_list.md`, `adas_pipeline_top.v`, `design_1_wrapper.v` | Confirms **AXI VDMA** (not DMA), **AXI4-Lite GP0**, **AXI4 HP0**, exact addresses. |
| **Slide 3 (Waveforms)** | `slide3_waveforms/` | **`M1_gaussian3x3_waveform.png`**, **`M2_sobel3x3_waveform.png`**, **`M3a_nms3x3_waveform.png`**, **`M3b_hysteresis3x3_waveform.png`**, **`M4_hough_lane_detector_waveform.png`**, **`M5_lane_overlay_waveform.png`**, `testbenches/*.v` | Rendered from **genuine XSim v2024.2 `all_modules.vcd`** simulation data! |
| **Slide 3 (Golden Model)** | `slide3_golden_model/` | `golden_model_verify.py`, **`golden_vs_fpga_summary.txt`**, `mem/*.mem`, `xsim_pass_fail_logs/*.log` | **76,800 / 76,800 (100.0000%) bit-exact match** between Python Golden Model and real ZedBoard silicon (`0` mismatches)! |
| **Slide 4 (Util & Timing)** | `slide4_utilization_timing/` | `utilization_impl.rpt`, `timing_summary.rpt`, `drc.rpt`, `gate_summary.txt`, `adas_pipeline_top_ooc_*.rpt`, **`timing_loop_log.md`** | Full SoC: LUT `20.89%`, FF `10.76%`, BRAM `40.00%` (56/140), DSP `40.45%` (89/220), `WNS=+0.440 ns`, `TNS=0`, `WHS=+0.017 ns`, `0` DRC errors. |
| **Slide 5 (Benchmarks)** | `slide5_benchmarks/` | **`benchmark_chart.png`**, `benchmark_results.txt`, `zedboard_baremetal_bench.c` | PL budget: **`1.569 ms` (`~637 FPS` ceiling vs `16.67 ms` target)**; XSDB wall-time (`36.656 ms` incl. JTAG overhead) logged. `bench.elf` ready for JTAG-free rerun once board reconnects. |
| **Slide 6 (Trade-offs)** | `slide6_tradeoffs/` | **`optimisation_evidence.md`**, `rtl/*.v` (all M1–M5 RTL) | Exact file & line proof for L1 magnitude, 4-sector direction, decoupled BRAM Hough, Bresenham ROI, 3-stage DSP pipeline, Q18 overlay, and 1-frame lane latency. |
