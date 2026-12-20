# Slide 6 — Hardware Optimisation Evidence (Exact RTL Locations)

All RTL files are copied verbatim inside `ppt_package/slide6_tradeoffs/rtl/`.

| Optimisation | Implemented? | Exact File & Lines | Proof / Details |
|---|---|---|---|
| **L1 gradient magnitude** (replaces `sqrt(Gx²+Gy²)`) | **YES** | `sobel3x3.v` L62–L66 | `ax = |gx_r|; ay = |gy_r|; sum = ax + ay; mag10 = sum[11:2]; mag = (mag10[9:8]!=0) ? 255 : mag10[7:0];` (0 DSP48, 0 sqrt) |
| **4-sector edge direction** (replaces `atan2`) | **YES** | `sobel3x3.v` L68–L75 | `d0 = (|Gy|*8 <= |Gx|*3); d2 = (|Gy|*2 >= |Gx|*5); same = (gx[11]==gy[11]); dir = d0?0 : d2?2 : same?1 : 3;` (shift-add only, 0 DSP48) |
| **Gaussian divisor `/16` as shift** | **YES** | `gaussian3x3.v` L140–L148 | Separable `[1 2 1]` column sums → row sum → `total[11:4]` (0 DSP48) |
| **Single-pass 3×3 hysteresis** (`HI=80, LO=40`) | **YES** | `hysteresis3x3.v` L50–L62 | Non-recursive 8-neighbour strong check matches Python Golden Model bit-exact (76,800/76,800 on ZedBoard silicon) |
| **Decoupled Hough accumulator in SDP BRAM** | **YES** | `m4_hough_accum_bank.v` L27–L99 | 52 banks (`GEN_HOUGH_BANKS[0:51]`, 736×10-bit each) inferred as **52 `RAMB18E1`** (`0` LUTRAM), reset-free SDP + 1-cycle RMW forwarding + `~scan_en` guard |
| **Exact Bresenham ROI edge tracker** | **YES** | `m4_hough_lane_detector.v` | Eliminated combinational `/119` divider (44 logic levels, `-19.721 ns` WNS) using EOL integer quotient/remainder update (0 dividers, 0 multipliers) |
| **3-stage per-bank Hough `rho` pipeline** | **YES** | `m4_hough_lane_detector.v` | `S1: vote_x_q/vote_y_q` → `S2: x_prod_q/y_prod_q` → `S3: vote_addr_q` + 4-cycle `ST_FLUSH` closed `-1.670 ns` DSP→BRAM path to **`+0.990 ns` OOC / `+0.440 ns` full SoC** |
| **Shared 4-stage coordinate FSM** | **YES** | `m4_hough_lane_detector.v` | Single pipelined `ST_COORD_PREP→SUB→MUL→WRITE` calculator reused across all 4 endpoints (`L_top, L_bot, R_top, R_bot`) |
| **Q18 fixed-point row accumulator (M5)** | **YES** | `m5_lane_overlay.v` | Replaced combinational `(dx*row_delta)/119` with `INV_ROW_SPAN_Q18 = 20'sd2204` slope computed once per frame + 29-bit EOL adder & clamp |
| **One-frame lane latency (two-pass architecture)** | **YES** | `adas_pipeline_top.v` | Pass 1 captures original grayscale into `gray_fb` (75 KB, 24× `RAMB36E1`) while M1–M4 compute lane endpoints; Pass 2 replays `gray_fb` single-shot with zero pixel offset through M5 (no second DDR3 read required!) |
| **Sticky completion flags for ARM polling** | **YES** | `adas_pipeline_top.v` | Latches `m4_done_sticky` / `m5_done_sticky` on AXI GPIO Ch2 while preserving 1-cycle internal `m4_done_pulse` → `u_m5.lane_result_valid` |
