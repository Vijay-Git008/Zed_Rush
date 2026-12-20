# ADAS Pipeline Autonomous Timing-Closure Loop Log

Target: `xc7z020clg484-1`, `clk_fpga_0` = **100.000 MHz** (10.000 ns period, 0.300 ns input jitter).  
Tool: **Vivado v2024.2** (project build version; 2026.2 not installed under `C:\Xilinx\Vivado`).  
Constraint guardrail: `timing_100mhz.xdc` disabled during BD synthesis; zero `set_false_path` / `set_multicycle_path` exceptions.

| Iter | Target / Mode | Files Touched | XSim (M4 / M5) | LUT % (LUTRAM) | FF % | BRAM % | DSP % | WNS (ns) | TNS (ns) | Failing EP | WHS (ns) | Top Failing Path |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 0 (baseline) | User-reported pre-fix | — | — | 27.02% | 10.10% | 40.00% (56/140) | 40.00% (88/220) | -22.284 | — | — | +0.045 | `play_cnt_reg[16]` -> `left_x_q_reg` / `right_x_q_reg` (39 lvls, fo=98) |
| 1 (BD wrapper) | `design_1_wrapper` (`opt_design` swept M4/M5/`gray_fb` due to `xlconstant_0=0` & unconnected status ports) | `m4_hough_accum_bank.v`, `m4_hough_lane_detector.v`, `m5_lane_overlay.v`, `adas_pipeline_top.v` | PASS / PASS | 10.48% (4.00%) | 6.97% | 4.29% (6/140) | 0.00% | +1.895 | 0.000 | 0 | +0.014 | *Invalid for M4/M5 signoff — dead logic pruned by `xlconstant_0=0`* |
| 1 (un-pruned OOC) | `adas_pipeline_top` OOC (all ports live, zero pruning) | same as Iter 1 | PASS / PASS | 13.95% (0.00%) | 3.28% | 37.14% (52/140: 24 RAMB36 + 56 RAMB18) | 36.36% (80/220) | **-19.721** | **-22120.578** | 2929 / 9844 | +0.134 | `u_m4/y_count_reg[1]` -> `roi_contains` `/119` -> `vote_en` (fo=54) -> `read_addr_q[9]_i_1__50` (fo=521) -> `GEN_HOUGH_BANKS[*]/read_addr_q_reg[*]/CE` (44 lvls, 29.313 ns) |
| 2 (un-pruned OOC) | `adas_pipeline_top` OOC (Bresenham ROI + 1-stage `vote_en_bank_q` pipeline) | `m4_hough_lane_detector.v` | PASS / PASS | 12.27% (0.00%) | 3.41% | 37.14% (52/140: 24 RAMB36 + 56 RAMB18) | 36.36% (80/220) | **-1.670** | **-406.843** | 592 / 10786 | +0.147 | `u_m4/p_0_out__10` (DSP48E1) -> `p_1_out__37` (DSP48E1) -> `CARRY4`x3 -> `GEN_HOUGH_BANKS[39]/mem_reg/ADDRBWRADDR[6]` (6 lvls, 10.901 ns) |
| 3 (un-pruned OOC) | `adas_pipeline_top` OOC (3-stage per-bank `calculate_rho` DSP/addr pipeline + 4-cycle `ST_FLUSH`) | `m4_hough_lane_detector.v` | PASS / PASS | 11.29% (0.00%) | 3.91% | 37.14% (52/140: 24 RAMB36 + 56 RAMB18) | 40.45% (89/220) | **+0.990** | **0.000** | **0 / 12410** | **+0.138** | **PASS** — worst met path: `u_m4/state_reg[3]` -> `gray_fb_reg_1_3__0/ENARDEN` (6 lvls, 8.364 ns) |

## Final Status: **PASS** (100 MHz un-pruned `adas_pipeline_top` closure)
- Setup: `WNS = +0.990 ns`, `TNS = 0.000 ns`, `0 / 12,410` failing endpoints
- Hold: `WHS = +0.138 ns`, `THS = 0.000 ns`, `0 / 12,410` failing endpoints
- Pulse Width: `WPWS = +4.500 ns`, `TPWS = 0.000 ns`, `0 / 4,405` failing endpoints
- BRAM Audit: `0` LUTRAM used (`0.00%`); all 52 `GEN_HOUGH_BANKS` inferred `RAMB18E1` + 4 Canny line-buffer `RAMB18E1` + 24 `gray_fb` `RAMB36E1` = **52 / 140 Block RAM Tiles (37.14%)**.
- Note on `design_1.bd` integration: `xlconstant_0` currently ties `mode_overlay_replay` to `0` and status outputs (`m4_frame_done`, `m4_busy`, `m5_frame_done`, `departure_warning`, `departure_offset`) are unconnected on `design_1_wrapper`, causing `opt_design` Phase Sweep to prune M4, M5, and `gray_fb` in the full BD wrapper. Connect `mode_overlay_replay` and status outputs (e.g., via AXI GPIO or EMIO) before generating the production bitstream.

