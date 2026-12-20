`timescale 1ns/1ps

// M4: streaming ROI + fixed-point Hough lane detector.
//
// Input contract:
//   * One 8-bit edge-map pixel per AXI4-Stream beat.
//   * TUSER marks start of frame (SOF).
//   * TLAST marks end of line (EOL).
//   * A non-zero TDATA value is treated as an edge pixel.
//
// Pipelined reduction & 4-stage coordinate FSM:
//   ST_REDUCE_L    -> finds left half (0..25) peak
//   ST_REDUCE_R    -> finds right half (26..51) peak
//   ST_COORD_PREP  -> registers rho_q10, y_sin_q10, recip_cos_q
//   ST_COORD_SUB   -> registers num_q10 = rho_q10 - y_sin_q10
//   ST_COORD_MUL   -> registers prod_q20 = num_q10 * recip_cos_q
//   ST_COORD_WRITE -> clamps and writes endpoint, then loops or clears
module m4_hough_lane_detector #(
    parameter integer IMAGE_WIDTH       = 320,
    parameter integer IMAGE_HEIGHT      = 240,
    parameter integer ROI_TOP_Y         = 120,
    parameter integer ROI_TOP_LEFT_X    = 100,
    parameter integer ROI_TOP_RIGHT_X   = 220,
    parameter integer RHO_BINS          = 736,
    parameter integer RHO_OFFSET        = 320,
    parameter integer MIN_VOTES         = 20
) (
    input  wire         aclk,
    input  wire         aresetn,

    input  wire [7:0]   s_axis_tdata,
    input  wire         s_axis_tvalid,
    output wire         s_axis_tready,
    input  wire         s_axis_tuser,
    input  wire         s_axis_tlast,

    // Pixel pass-through output. This allows the edge map to continue to
    // S2MM/frame storage while M4 accumulates Hough votes in parallel.
    output wire [7:0]   m_axis_tdata,
    output wire         m_axis_tvalid,
    input  wire         m_axis_tready,
    output wire         m_axis_tuser,
    output wire         m_axis_tlast,

    output reg          frame_done,
    output reg          busy,

    output reg          left_valid,
    output reg          right_valid,
    output reg [8:0]    left_top_x,
    output reg [8:0]    left_bottom_x,
    output reg [8:0]    right_top_x,
    output reg [8:0]    right_bottom_x,

    // Debug/verification outputs: selected Hough peak information.
    output reg [5:0]    left_theta_idx,
    output reg [5:0]    right_theta_idx,
    output reg [9:0]    left_rho_bin,
    output reg [9:0]    right_rho_bin,
    output reg [9:0]    left_peak_votes,
    output reg [9:0]    right_peak_votes
);

    localparam integer THETA_COUNT = 52;
    localparam signed [11:0] RHO_OFFSET_SIGNED = RHO_OFFSET;
    // Exact Bresenham ROI edge constants (eliminates combinational / local_den)
    localparam integer ROI_DEN     = (IMAGE_HEIGHT - 1 > ROI_TOP_Y) ? (IMAGE_HEIGHT - 1 - ROI_TOP_Y) : 1;
    localparam integer ROI_L_Q_INC = ROI_TOP_LEFT_X / ROI_DEN;
    localparam integer ROI_L_R_INC = ROI_TOP_LEFT_X % ROI_DEN;
    localparam integer ROI_R_NUM   = (IMAGE_WIDTH - 1 > ROI_TOP_RIGHT_X) ? (IMAGE_WIDTH - 1 - ROI_TOP_RIGHT_X) : 0;
    localparam integer ROI_R_Q_INC = ROI_R_NUM / ROI_DEN;
    localparam integer ROI_R_R_INC = ROI_R_NUM % ROI_DEN;

    localparam [3:0] ST_CLEAR       = 4'd0;
    localparam [3:0] ST_RUN         = 4'd1;
    localparam [3:0] ST_FLUSH       = 4'd2;
    localparam [3:0] ST_SCAN        = 4'd3;
    localparam [3:0] ST_REDUCE_L    = 4'd4;
    localparam [3:0] ST_REDUCE_R    = 4'd5;
    localparam [3:0] ST_COORD_PREP  = 4'd6;
    localparam [3:0] ST_COORD_SUB   = 4'd7;
    localparam [3:0] ST_COORD_MUL   = 4'd8;
    localparam [3:0] ST_COORD_WRITE = 4'd9;

    reg [3:0] state;
    reg       fit_done_pending;
    reg [9:0] clear_addr;
    reg [9:0] scan_addr;
    reg       scan_phase;
    reg [1:0] flush_cnt;

    reg [8:0] x_count;
    reg [7:0] y_count;

    // Exact per-row ROI bounds updated once per EOL (0 dividers, 0 multipliers)
    reg [8:0] roi_left_q;
    reg [8:0] roi_right_q;
    reg [8:0] roi_left_rem_q;
    reg [8:0] roi_right_rem_q;

    // 1-stage registered vote pipeline decoupling ROI/AXIS from the 52 Hough banks
    reg       vote_en_s1_q;
    reg [8:0] vote_x_q;
    reg [7:0] vote_y_q;

    wire [8:0] pixel_x;
    wire [7:0] pixel_y;
    wire [7:0] next_y_w;
    wire       pixel_fire;
    wire       roi_pixel;
    wire       vote_en_next;
    wire       scan_en;

    wire [9:0] roi_left_sum_w  = {1'b0, roi_left_rem_q}  + ROI_L_R_INC[9:0];
    wire [9:0] roi_right_sum_w = {1'b0, roi_right_rem_q} + ROI_R_R_INC[9:0];

    assign s_axis_tready = (state == ST_RUN) && m_axis_tready;
    assign m_axis_tdata  = s_axis_tdata;
    assign m_axis_tvalid = (state == ST_RUN) && s_axis_tvalid;
    assign m_axis_tuser  = s_axis_tuser;
    assign m_axis_tlast  = s_axis_tlast;
    assign pixel_fire    = s_axis_tvalid && s_axis_tready;
    assign pixel_x       = s_axis_tuser ? 9'd0 : x_count;
    assign pixel_y       = s_axis_tuser ? 8'd0 : y_count;
    assign next_y_w      = pixel_y + 8'd1;
    assign scan_en       = (state == ST_SCAN) && (scan_phase == 1'b0);
    assign roi_pixel     = (pixel_y >= ROI_TOP_Y) && (pixel_y < IMAGE_HEIGHT) &&
                           (pixel_x >= roi_left_q) && (pixel_x <= roi_right_q);
    assign vote_en_next  = pixel_fire && (s_axis_tdata != 8'd0) && roi_pixel;

    // Per-theta accumulator and its registered scan output.
    // 3-stage rho pipeline per bank breaks DSP->DSP->CARRY4->BRAM path for 100 MHz closure:
    //   S1 (top): vote_x_q / vote_y_q / vote_en_s1_q
    //   S2 (per-bank): x_prod_q = vote_x_q * cos, y_prod_q = vote_y_q * sin
    //   S3 (per-bank): vote_addr_q = clamp(((x_prod_q + y_prod_q) >>> 10) + RHO_OFFSET)
    wire [9:0] bank_scan_data [0:THETA_COUNT-1];

    genvar g;
    generate
        for (g = 0; g < THETA_COUNT; g = g + 1) begin : GEN_HOUGH_BANKS
            localparam [5:0] THETA_INDEX = g;
            localparam signed [11:0] COS_VAL = cos_q10(THETA_INDEX);
            localparam signed [11:0] SIN_VAL = sin_q10(THETA_INDEX);

            reg signed [19:0] x_prod_q;
            reg signed [19:0] y_prod_q;
            reg               vote_en_s2_q;

            reg        [9:0]  vote_addr_q;
            (* equivalent_register_removal = "no" *) reg vote_en_s3_q;

            wire signed [20:0] dot_w = x_prod_q + y_prod_q;
            wire signed [11:0] rho_w = $signed({dot_w[20], dot_w[20:10]}) + RHO_OFFSET_SIGNED;
            wire        [9:0]  rho_clamped_w = (rho_w < 12'sd0) ? 10'd0 :
                                               (rho_w >= RHO_BINS) ? (RHO_BINS - 1) :
                                               rho_w[9:0];

            always @(posedge aclk) begin
                if (!aresetn) begin
                    x_prod_q     <= 20'sd0;
                    y_prod_q     <= 20'sd0;
                    vote_en_s2_q <= 1'b0;
                    vote_addr_q  <= 10'd0;
                    vote_en_s3_q <= 1'b0;
                end else begin
                    vote_en_s2_q <= vote_en_s1_q;
                    if (vote_en_s1_q) begin
                        x_prod_q <= $signed({1'b0, vote_x_q}) * COS_VAL;
                        y_prod_q <= $signed({1'b0, vote_y_q}) * SIN_VAL;
                    end

                    vote_en_s3_q <= vote_en_s2_q;
                    if (vote_en_s2_q) begin
                        vote_addr_q <= rho_clamped_w;
                    end
                end
            end

            m4_hough_accum_bank #(
                .ADDR_WIDTH(10),
                .DEPTH(RHO_BINS),
                .COUNT_WIDTH(10)
            ) u_accum_bank (
                .clk        (aclk),
                .resetn     (aresetn),
                .clear_en   (state == ST_CLEAR),
                .clear_addr (clear_addr),
                .vote_en    (vote_en_s3_q),
                .vote_addr  (vote_addr_q),
                .scan_en    (scan_en),
                .scan_addr  (scan_addr),
                .scan_data  (bank_scan_data[g])
            );
        end
    endgenerate

    reg [9:0] max_vote [0:THETA_COUNT-1];
    reg [9:0] max_rho  [0:THETA_COUNT-1];

    integer i;
    reg [5:0]  reduce_index;
    reg [9:0]  best_votes_q;
    reg [9:0]  best_rho_q;
    reg [5:0]  best_theta_q;

    // 4-stage coordinate FSM registers
    reg [1:0]         coord_step;
    reg [5:0]         coord_theta_in;
    reg [9:0]         coord_rho_in;
    reg [7:0]         coord_y_in;
    reg signed [21:0] coord_rho_q10;
    reg signed [20:0] coord_y_sin_q10;
    reg signed [15:0] coord_recip_cos_q;
    reg signed [22:0] coord_num_q10;
    reg signed [38:0] coord_prod_q20;

    wire signed [18:0] coord_x_int_w = coord_prod_q20[38:20];
    wire [8:0]         coord_x_clamped_w = (coord_x_int_w < 0) ? 9'd0 :
                                           (coord_x_int_w >= IMAGE_WIDTH) ? (IMAGE_WIDTH - 1) :
                                           coord_x_int_w[8:0];

    always @(*) begin
        case (coord_step)
            2'd0: begin
                coord_theta_in = left_theta_idx;
                coord_rho_in   = left_rho_bin;
                coord_y_in     = ROI_TOP_Y[7:0];
            end
            2'd1: begin
                coord_theta_in = left_theta_idx;
                coord_rho_in   = left_rho_bin;
                coord_y_in     = (IMAGE_HEIGHT - 1);
            end
            2'd2: begin
                coord_theta_in = right_theta_idx;
                coord_rho_in   = right_rho_bin;
                coord_y_in     = ROI_TOP_Y[7:0];
            end
            default: begin
                coord_theta_in = right_theta_idx;
                coord_rho_in   = right_rho_bin;
                coord_y_in     = (IMAGE_HEIGHT - 1);
            end
        endcase
    end

    // Theta order matches the supplied Golden Model:
    //   indices 0..25  = 20,22,...,70 degrees
    //   indices 26..51 = 110,112,...,160 degrees
    function signed [11:0] cos_q10;
        input [5:0] index;
        begin
            case (index)
                0:cos_q10=962;   1:cos_q10=949;   2:cos_q10=935;   3:cos_q10=920;
                4:cos_q10=904;   5:cos_q10=887;   6:cos_q10=868;   7:cos_q10=849;
                8:cos_q10=828;   9:cos_q10=807;  10:cos_q10=784;  11:cos_q10=761;
               12:cos_q10=737;  13:cos_q10=711;  14:cos_q10=685;  15:cos_q10=658;
               16:cos_q10=630;  17:cos_q10=602;  18:cos_q10=573;  19:cos_q10=543;
               20:cos_q10=512;  21:cos_q10=481;  22:cos_q10=449;  23:cos_q10=416;
               24:cos_q10=384;  25:cos_q10=350;
               26:cos_q10=-350; 27:cos_q10=-384; 28:cos_q10=-416; 29:cos_q10=-449;
               30:cos_q10=-481; 31:cos_q10=-512; 32:cos_q10=-543; 33:cos_q10=-573;
               34:cos_q10=-602; 35:cos_q10=-630; 36:cos_q10=-658; 37:cos_q10=-685;
               38:cos_q10=-711; 39:cos_q10=-737; 40:cos_q10=-761; 41:cos_q10=-784;
               42:cos_q10=-807; 43:cos_q10=-828; 44:cos_q10=-849; 45:cos_q10=-868;
               46:cos_q10=-887; 47:cos_q10=-904; 48:cos_q10=-920; 49:cos_q10=-935;
               50:cos_q10=-949; 51:cos_q10=-962;
                default: cos_q10=0;
            endcase
        end
    endfunction

    function signed [11:0] sin_q10;
        input [5:0] index;
        begin
            case (index)
                0:sin_q10=350;   1:sin_q10=384;   2:sin_q10=416;   3:sin_q10=449;
                4:sin_q10=481;   5:sin_q10=512;   6:sin_q10=543;   7:sin_q10=573;
                8:sin_q10=602;   9:sin_q10=630;  10:sin_q10=658;  11:sin_q10=685;
               12:sin_q10=711;  13:sin_q10=737;  14:sin_q10=761;  15:sin_q10=784;
               16:sin_q10=807;  17:sin_q10=828;  18:sin_q10=849;  19:sin_q10=868;
               20:sin_q10=887;  21:sin_q10=904;  22:sin_q10=920;  23:sin_q10=935;
               24:sin_q10=949;  25:sin_q10=962;
               26:sin_q10=962;  27:sin_q10=949;  28:sin_q10=935;  29:sin_q10=920;
               30:sin_q10=904;  31:sin_q10=887;  32:sin_q10=868;  33:sin_q10=849;
               34:sin_q10=828;  35:sin_q10=807;  36:sin_q10=784;  37:sin_q10=761;
               38:sin_q10=737;  39:sin_q10=711;  40:sin_q10=685;  41:sin_q10=658;
               42:sin_q10=630;  43:sin_q10=602;  44:sin_q10=573;  45:sin_q10=543;
               46:sin_q10=512;  47:sin_q10=481;  48:sin_q10=449;  49:sin_q10=416;
               50:sin_q10=384;  51:sin_q10=350;
                default: sin_q10=0;
            endcase
        end
    endfunction

    function signed [15:0] reciprocal_cos_q10;
        input [5:0] index;
        begin
            case (index)
                0:reciprocal_cos_q10=1090;   1:reciprocal_cos_q10=1105;
                2:reciprocal_cos_q10=1121;   3:reciprocal_cos_q10=1140;
                4:reciprocal_cos_q10=1160;   5:reciprocal_cos_q10=1182;
                6:reciprocal_cos_q10=1208;   7:reciprocal_cos_q10=1235;
                8:reciprocal_cos_q10=1266;   9:reciprocal_cos_q10=1299;
               10:reciprocal_cos_q10=1337;  11:reciprocal_cos_q10=1378;
               12:reciprocal_cos_q10=1423;  13:reciprocal_cos_q10=1475;
               14:reciprocal_cos_q10=1531;  15:reciprocal_cos_q10=1594;
               16:reciprocal_cos_q10=1664;  17:reciprocal_cos_q10=1742;
               18:reciprocal_cos_q10=1830;  19:reciprocal_cos_q10=1931;
               20:reciprocal_cos_q10=2048;  21:reciprocal_cos_q10=2180;
               22:reciprocal_cos_q10=2335;  23:reciprocal_cos_q10=2521;
               24:reciprocal_cos_q10=2731;  25:reciprocal_cos_q10=2996;
               26:reciprocal_cos_q10=-2996; 27:reciprocal_cos_q10=-2731;
               28:reciprocal_cos_q10=-2521; 29:reciprocal_cos_q10=-2335;
               30:reciprocal_cos_q10=-2180; 31:reciprocal_cos_q10=-2048;
               32:reciprocal_cos_q10=-1931; 33:reciprocal_cos_q10=-1830;
               34:reciprocal_cos_q10=-1742; 35:reciprocal_cos_q10=-1664;
               36:reciprocal_cos_q10=-1594; 37:reciprocal_cos_q10=-1531;
               38:reciprocal_cos_q10=-1475; 39:reciprocal_cos_q10=-1423;
               40:reciprocal_cos_q10=-1378; 41:reciprocal_cos_q10=-1337;
               42:reciprocal_cos_q10=-1299; 43:reciprocal_cos_q10=-1266;
               44:reciprocal_cos_q10=-1235; 45:reciprocal_cos_q10=-1208;
               46:reciprocal_cos_q10=-1182; 47:reciprocal_cos_q10=-1160;
               48:reciprocal_cos_q10=-1140; 49:reciprocal_cos_q10=-1121;
               50:reciprocal_cos_q10=-1105; 51:reciprocal_cos_q10=-1090;
                default: reciprocal_cos_q10=0;
            endcase
        end
    endfunction

    function [9:0] calculate_rho;
        input [8:0] x;
        input [7:0] y;
        input [5:0] theta_index;
        reg signed [31:0] x_product;
        reg signed [31:0] y_product;
        reg signed [31:0] dot_product;
        reg signed [31:0] rho_value;
        reg signed [31:0] x_value;
        reg signed [31:0] y_value;
        reg signed [31:0] cos_value;
        reg signed [31:0] sin_value;
        begin
            x_value   = x;
            y_value   = y;
            cos_value = cos_q10(theta_index);
            sin_value = sin_q10(theta_index);
            x_product = x_value * cos_value;
            y_product = y_value * sin_value;
            dot_product = x_product + y_product;
            rho_value   = (dot_product >>> 10) + RHO_OFFSET;
            if (rho_value < 0)
                calculate_rho = 10'd0;
            else if (rho_value >= RHO_BINS)
                calculate_rho = RHO_BINS - 1;
            else
                calculate_rho = rho_value[9:0];
        end
    endfunction

    always @(posedge aclk) begin
        if (!aresetn) begin
            state             <= ST_CLEAR;
            fit_done_pending  <= 1'b0;
            clear_addr        <= 10'd0;
            scan_addr         <= 10'd0;
            scan_phase        <= 1'b0;
            flush_cnt         <= 2'd0;
            x_count           <= 9'd0;
            y_count           <= 8'd0;
            roi_left_q        <= ROI_TOP_LEFT_X[8:0];
            roi_right_q       <= ROI_TOP_RIGHT_X[8:0];
            roi_left_rem_q    <= 9'd0;
            roi_right_rem_q   <= 9'd0;
            vote_en_s1_q      <= 1'b0;
            vote_x_q          <= 9'd0;
            vote_y_q          <= 8'd0;
            frame_done        <= 1'b0;
            busy              <= 1'b1;
            left_valid        <= 1'b0;
            right_valid       <= 1'b0;
            left_top_x        <= 9'd0;
            left_bottom_x     <= 9'd0;
            right_top_x       <= 9'd0;
            right_bottom_x    <= 9'd0;
            left_theta_idx    <= 6'd0;
            right_theta_idx   <= 6'd0;
            left_rho_bin      <= 10'd0;
            right_rho_bin     <= 10'd0;
            left_peak_votes   <= 10'd0;
            right_peak_votes  <= 10'd0;
            reduce_index      <= 6'd0;
            best_votes_q      <= 10'd0;
            best_rho_q        <= 10'd0;
            best_theta_q      <= 6'd0;
            coord_step        <= 2'd0;
            coord_rho_q10     <= 22'sd0;
            coord_y_sin_q10   <= 21'sd0;
            coord_recip_cos_q <= 16'sd0;
            coord_num_q10     <= 23'sd0;
            coord_prod_q20    <= 39'sd0;
            for (i = 0; i < THETA_COUNT; i = i + 1) begin
                max_vote[i] <= 10'd0;
                max_rho[i]  <= 10'd0;
            end
        end else begin
            frame_done <= fit_done_pending;
            fit_done_pending <= 1'b0;
            busy       <= (state != ST_RUN);

            // Registered vote pipeline stage 1 feeding all 52 Hough banks
            vote_en_s1_q <= vote_en_next;
            if (vote_en_next) begin
                vote_x_q <= pixel_x;
                vote_y_q <= pixel_y;
            end

            case (state)
                ST_CLEAR: begin
                    if (clear_addr == RHO_BINS - 1) begin
                        clear_addr      <= 10'd0;
                        roi_left_q      <= ROI_TOP_LEFT_X[8:0];
                        roi_right_q     <= ROI_TOP_RIGHT_X[8:0];
                        roi_left_rem_q  <= 9'd0;
                        roi_right_rem_q <= 9'd0;
                        state           <= ST_RUN;
                    end else begin
                        clear_addr <= clear_addr + 10'd1;
                    end
                end

                ST_RUN: begin
                    if (pixel_fire) begin
                        if (s_axis_tlast) begin
                            x_count <= 9'd0;
                            y_count <= next_y_w;
                            if (next_y_w == ROI_TOP_Y) begin
                                roi_left_q      <= ROI_TOP_LEFT_X[8:0];
                                roi_right_q     <= ROI_TOP_RIGHT_X[8:0];
                                roi_left_rem_q  <= 9'd0;
                                roi_right_rem_q <= 9'd0;
                            end else if ((next_y_w > ROI_TOP_Y) && (next_y_w < IMAGE_HEIGHT)) begin
                                if (roi_left_sum_w >= ROI_DEN) begin
                                    roi_left_q     <= roi_left_q - (ROI_L_Q_INC[8:0] + 9'd1);
                                    roi_left_rem_q <= roi_left_sum_w[8:0] - ROI_DEN[8:0];
                                end else begin
                                    roi_left_q     <= roi_left_q - ROI_L_Q_INC[8:0];
                                    roi_left_rem_q <= roi_left_sum_w[8:0];
                                end

                                if (roi_right_sum_w >= ROI_DEN) begin
                                    roi_right_q     <= roi_right_q + (ROI_R_Q_INC[8:0] + 9'd1);
                                    roi_right_rem_q <= roi_right_sum_w[8:0] - ROI_DEN[8:0];
                                end else begin
                                    roi_right_q     <= roi_right_q + ROI_R_Q_INC[8:0];
                                    roi_right_rem_q <= roi_right_sum_w[8:0];
                                end
                            end
                        end else begin
                            x_count <= pixel_x + 9'd1;
                            y_count <= pixel_y;
                        end

                        if (s_axis_tlast && (pixel_y == IMAGE_HEIGHT - 1)) begin
                            state       <= ST_FLUSH;
                            flush_cnt   <= 2'd0;
                            scan_addr   <= 10'd0;
                            scan_phase  <= 1'b0;
                            for (i = 0; i < THETA_COUNT; i = i + 1) begin
                                max_vote[i] <= 10'd0;
                                max_rho[i]  <= 10'd0;
                            end
                        end
                    end
                end

                // Four-cycle flush to drain S1 -> S2 -> S3 -> BRAM read -> RMW writeback
                ST_FLUSH: begin
                    if (flush_cnt != 2'd3) begin
                        flush_cnt <= flush_cnt + 2'd1;
                    end else begin
                        flush_cnt  <= 2'd0;
                        scan_addr  <= 10'd0;
                        scan_phase <= 1'b0;
                        state      <= ST_SCAN;
                    end
                end

                ST_SCAN: begin
                    if (!scan_phase) begin
                        scan_phase <= 1'b1;
                    end else begin
                        scan_phase <= 1'b0;
                        for (i = 0; i < THETA_COUNT; i = i + 1) begin
                            if (bank_scan_data[i] > max_vote[i]) begin
                                max_vote[i] <= bank_scan_data[i];
                                max_rho[i]  <= scan_addr;
                            end
                        end

                        if (scan_addr == RHO_BINS - 1) begin
                            best_votes_q <= 10'd0;
                            best_rho_q   <= 10'd0;
                            best_theta_q <= 6'd0;
                            reduce_index <= 6'd0;
                            state        <= ST_REDUCE_L;
                        end else begin
                            scan_addr <= scan_addr + 10'd1;
                        end
                    end
                end

                // Cycle-by-cycle left half reduction (0..25)
                ST_REDUCE_L: begin
                    if (reduce_index < 6'd26) begin
                        if (max_vote[reduce_index] > best_votes_q) begin
                            best_votes_q <= max_vote[reduce_index];
                            best_rho_q   <= max_rho[reduce_index];
                            best_theta_q <= reduce_index;
                        end
                        reduce_index <= reduce_index + 6'd1;
                    end else begin
                        left_peak_votes <= best_votes_q;
                        left_rho_bin    <= best_rho_q;
                        left_theta_idx  <= best_theta_q;
                        left_valid      <= (best_votes_q >= MIN_VOTES);

                        best_votes_q    <= 10'd0;
                        best_rho_q      <= 10'd0;
                        best_theta_q    <= 6'd26;
                        reduce_index    <= 6'd26;
                        state           <= ST_REDUCE_R;
                    end
                end

                // Cycle-by-cycle right half reduction (26..51)
                ST_REDUCE_R: begin
                    if (reduce_index < 6'd52) begin
                        if (max_vote[reduce_index] > best_votes_q) begin
                            best_votes_q <= max_vote[reduce_index];
                            best_rho_q   <= max_rho[reduce_index];
                            best_theta_q <= reduce_index;
                        end
                        reduce_index <= reduce_index + 6'd1;
                    end else begin
                        right_peak_votes <= best_votes_q;
                        right_rho_bin    <= best_rho_q;
                        right_theta_idx  <= best_theta_q;
                        right_valid      <= (best_votes_q >= MIN_VOTES);
                        coord_step       <= 2'd0;
                        state            <= ST_COORD_PREP;
                    end
                end

                // 4-stage coordinate FSM: shared pipelined endpoint calculator
                ST_COORD_PREP: begin
                    coord_rho_q10     <= ($signed({2'b00, coord_rho_in}) - RHO_OFFSET_SIGNED) <<< 10;
                    coord_y_sin_q10   <= $signed({1'b0, coord_y_in}) * sin_q10(coord_theta_in);
                    coord_recip_cos_q <= reciprocal_cos_q10(coord_theta_in);
                    state             <= ST_COORD_SUB;
                end

                ST_COORD_SUB: begin
                    coord_num_q10 <= coord_rho_q10 - coord_y_sin_q10;
                    state         <= ST_COORD_MUL;
                end

                ST_COORD_MUL: begin
                    coord_prod_q20 <= coord_num_q10 * coord_recip_cos_q;
                    state          <= ST_COORD_WRITE;
                end

                ST_COORD_WRITE: begin
                    case (coord_step)
                        2'd0: if (left_valid)  left_top_x     <= coord_x_clamped_w;
                        2'd1: if (left_valid)  left_bottom_x  <= coord_x_clamped_w;
                        2'd2: if (right_valid) right_top_x    <= coord_x_clamped_w;
                        2'd3: if (right_valid) right_bottom_x <= coord_x_clamped_w;
                    endcase

                    if (coord_step == 2'd3) begin
                        fit_done_pending <= 1'b1;
                        clear_addr       <= 10'd0;
                        coord_step       <= 2'd0;
                        state            <= ST_CLEAR;
                    end else begin
                        coord_step <= coord_step + 2'd1;
                        state      <= ST_COORD_PREP;
                    end
                end

                default: begin
                    state      <= ST_CLEAR;
                    clear_addr <= 10'd0;
                end
            endcase
        end
    end

endmodule
