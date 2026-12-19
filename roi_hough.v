`timescale 1ns / 1ps

// -----------------------------------------------------------------------------
// M4: ROI masker + serial Hough-transform lane detector
// Target: Zynq-7000 / Vivado, Verilog-2001
//
// Stream convention used by this module (must match the upstream RTL):
//   s_tuser = start of frame (SOF), asserted on pixel (0,0)
//   s_tlast = end of line (EOL), asserted on the last pixel of each row
//   s_tdata != 0 means an edge pixel; s_tdata == 0 means background
//   Coordinates advance only on s_tvalid && s_tready.
//
// ROI: tapered road trapezoid centred on roi_apex_x. At roi_y_top its
// half-width is roi_half_w/4; at the bottom row it is roi_half_w.
// Hough: 22 normal-angle bins, 20..70 and 110..160 degrees in 5-degree steps,
// Q8 sine/cosine constants, rho bins -200..+200, 8-bit saturating votes.
// Output coordinates are the line intersections at roi_y_top and image bottom.
// lane_found = {right_found, left_found}.
//
// IMPORTANT ARCHITECTURE NOTE:
// This first functional version buffers edge coordinates for one frame and
// then runs clear/vote/peak-scan. It deasserts s_tready while that work runs.
// It is useful for M4 simulation and Review-2 functional verification, but it
// is NOT yet a zero-bubble continuous-frame implementation. For the final
// streaming system, place a suitably sized FIFO on the Canny->Hough branch or
// upgrade this block to ping-pong edge buffers / parallel voting.
// -----------------------------------------------------------------------------

module roi_hough #(
    parameter integer FRAME_WIDTH  = 320,
    parameter integer FRAME_HEIGHT = 240,
    parameter integer MAX_POINTS   = 2048,
    parameter integer RHO_MAX      = 200,
    parameter integer MIN_VOTES    = 20
)(
    input  wire        clk,
    input  wire        rst_n,       // synchronous, active-low reset

    input  wire [7:0]  s_tdata,
    input  wire        s_tvalid,
    input  wire        s_tlast,     // end of line
    input  wire        s_tuser,     // start of frame
    output wire        s_tready,

    input  wire [7:0]  roi_y_top,
    input  wire [8:0]  roi_apex_x,
    input  wire [8:0]  roi_half_w,

    output reg         lane_valid, // 1-cycle pulse when lane result is ready
    output reg  [1:0]  lane_found, // {right_found, left_found}
    output reg  [8:0]  l_xb,       // left lane x at bottom row
    output reg  [8:0]  l_xt,       // left lane x at ROI top row
    output reg  [8:0]  r_xb,       // right lane x at bottom row
    output reg  [8:0]  r_xt        // right lane x at ROI top row
);

    localparam integer THETA_COUNT = 22;
    localparam integer RHO_BINS    = (2 * RHO_MAX) + 1;
    localparam integer POINT_W     = (MAX_POINTS < 2) ? 1 : $clog2(MAX_POINTS + 1);
    localparam integer RHO_W       = (RHO_BINS < 2) ? 1 : $clog2(RHO_BINS);

    localparam [3:0] ST_CAPTURE    = 4'd0;
    localparam [3:0] ST_CLEAR      = 4'd1;
    localparam [3:0] ST_POINT_READ = 4'd2;
    localparam [3:0] ST_VOTE_ADDR  = 4'd3;
    localparam [3:0] ST_ACC_READ   = 4'd4;
    localparam [3:0] ST_ACC_WRITE  = 4'd5;
    localparam [3:0] ST_SCAN_READ  = 4'd6;
    localparam [3:0] ST_SCAN_EVAL  = 4'd7;
    localparam [3:0] ST_CALC       = 4'd8;

    reg [3:0] state;
    reg [8:0] x_count;
    reg [7:0] y_count;

    reg [16:0] edge_points [0:MAX_POINTS-1]; // {x[8:0], y[7:0]}
    reg [POINT_W-1:0] point_count;
    reg [POINT_W-1:0] points_to_process;
    reg [POINT_W-1:0] point_index;
    reg point_overflow;

    // One bank per theta; sequential read/modify/write allows BRAM inference.
    reg [7:0] vote_mem [0:THETA_COUNT-1][0:RHO_BINS-1];

    reg [4:0] clear_theta;
    reg [RHO_W-1:0] clear_rho;
    reg [4:0] theta_index;
    reg [4:0] vote_theta_latched;
    reg [RHO_W-1:0] vote_rho_latched;
    reg [7:0] vote_value_reg;

    reg [8:0] point_x_reg;
    reg [7:0] point_y_reg;

    reg [4:0] scan_theta;
    reg [RHO_W-1:0] scan_rho;
    reg [7:0] scan_vote_reg;

    reg [7:0] best_left_votes;
    reg [7:0] best_right_votes;
    reg signed [9:0] best_left_rho;
    reg signed [9:0] best_right_rho;
    reg [4:0] best_left_theta;
    reg [4:0] best_right_theta;

    wire [8:0] cur_x = s_tuser ? 9'd0 : x_count;
    wire [7:0] cur_y = s_tuser ? 8'd0 : y_count;
    wire capture_edge;
    wire frame_end;

    assign s_tready = (state == ST_CAPTURE);
    assign capture_edge = (s_tdata != 8'h00) &&
                          roi_inside(cur_x, cur_y, roi_y_top,
                                     roi_apex_x, roi_half_w);
    assign frame_end = s_tlast && (cur_y == (FRAME_HEIGHT - 1));

    // -------------------------------------------------------------------------
    // Fixed-point trig lookup tables. Values are round(sin/cos(theta)*256).
    // -------------------------------------------------------------------------
    function signed [9:0] cos_q8;
        input [4:0] idx;
        begin
            case (idx)
                0:  cos_q8 =  10'sd241; // 20
                1:  cos_q8 =  10'sd232; // 25
                2:  cos_q8 =  10'sd222; // 30
                3:  cos_q8 =  10'sd210; // 35
                4:  cos_q8 =  10'sd196; // 40
                5:  cos_q8 =  10'sd181; // 45
                6:  cos_q8 =  10'sd165; // 50
                7:  cos_q8 =  10'sd147; // 55
                8:  cos_q8 =  10'sd128; // 60
                9:  cos_q8 =  10'sd108; // 65
                10: cos_q8 =  10'sd88;  // 70
                11: cos_q8 = -10'sd88;  // 110
                12: cos_q8 = -10'sd108; // 115
                13: cos_q8 = -10'sd128; // 120
                14: cos_q8 = -10'sd147; // 125
                15: cos_q8 = -10'sd165; // 130
                16: cos_q8 = -10'sd181; // 135
                17: cos_q8 = -10'sd196; // 140
                18: cos_q8 = -10'sd210; // 145
                19: cos_q8 = -10'sd222; // 150
                20: cos_q8 = -10'sd232; // 155
                21: cos_q8 = -10'sd241; // 160
                default: cos_q8 = 10'sd0;
            endcase
        end
    endfunction

    function signed [9:0] sin_q8;
        input [4:0] idx;
        begin
            case (idx)
                0:  sin_q8 = 10'sd88;  // 20
                1:  sin_q8 = 10'sd108; // 25
                2:  sin_q8 = 10'sd128; // 30
                3:  sin_q8 = 10'sd147; // 35
                4:  sin_q8 = 10'sd165; // 40
                5:  sin_q8 = 10'sd181; // 45
                6:  sin_q8 = 10'sd196; // 50
                7:  sin_q8 = 10'sd210; // 55
                8:  sin_q8 = 10'sd222; // 60
                9:  sin_q8 = 10'sd232; // 65
                10: sin_q8 = 10'sd241; // 70
                11: sin_q8 = 10'sd241; // 110
                12: sin_q8 = 10'sd232; // 115
                13: sin_q8 = 10'sd222; // 120
                14: sin_q8 = 10'sd210; // 125
                15: sin_q8 = 10'sd196; // 130
                16: sin_q8 = 10'sd181; // 135
                17: sin_q8 = 10'sd165; // 140
                18: sin_q8 = 10'sd147; // 145
                19: sin_q8 = 10'sd128; // 150
                20: sin_q8 = 10'sd108; // 155
                21: sin_q8 = 10'sd88;  // 160
                default: sin_q8 = 10'sd0;
            endcase
        end
    endfunction

    // Symmetric trapezoid: top half-width = bottom half-width/4.
    function roi_inside;
        input [8:0] x;
        input [7:0] y;
        input [7:0] y_top;
        input [8:0] apex_x;
        input [8:0] bottom_half_w;
        integer span;
        integer y_offset;
        integer dx;
        integer top_half_w;
        integer lhs;
        integer rhs;
        begin
            roi_inside = 1'b0;
            span = (FRAME_HEIGHT - 1) - y_top;
            if ((y >= y_top) && (y < FRAME_HEIGHT) && (span > 0)) begin
                y_offset = y - y_top;
                if (x >= apex_x)
                    dx = x - apex_x;
                else
                    dx = apex_x - x;
                top_half_w = bottom_half_w >> 2;
                lhs = dx * span;
                rhs = (top_half_w * (span - y_offset)) +
                      (bottom_half_w * y_offset);
                roi_inside = (lhs <= rhs);
            end
        end
    endfunction

    // Current point in centred image coordinates.
    wire signed [9:0] x_centered = $signed({1'b0, point_x_reg}) - 10'sd160;
    wire signed [8:0] y_centered = $signed({1'b0, point_y_reg}) - 9'sd120;
    wire signed [9:0] cos_now = cos_q8(theta_index);
    wire signed [9:0] sin_now = sin_q8(theta_index);
    wire signed [19:0] x_product = x_centered * cos_now;
    wire signed [19:0] y_product = y_centered * sin_now;
    wire signed [20:0] rho_sum = {x_product[19], x_product} +
                                 {y_product[19], y_product};
    wire signed [12:0] rho_value = rho_sum >>> 8;
    wire [RHO_W-1:0] rho_address = rho_value + RHO_MAX;

    // Convert a detected polar line back to x at a specified image row.
    // The division is synthesizable, but can be replaced later by a reciprocal
    // LUT/multiply if timing or area reports show it is a critical path.
    function integer line_x_at_y;
        input signed [9:0] rho;
        input [4:0] theta_idx;
        input [7:0] y_pixel;
        integer y_rel;
        integer numerator;
        integer denominator;
        integer x_rel;
        begin
            y_rel = y_pixel;
            y_rel = y_rel - 120;
            numerator = (rho * 256) - (y_rel * sin_q8(theta_idx));
            denominator = cos_q8(theta_idx);
            if (denominator != 0)
                x_rel = numerator / denominator;
            else
                x_rel = 0;
            line_x_at_y = x_rel + 160;
        end
    endfunction

    function [8:0] clamp_x;
        input integer x_value;
        begin
            if (x_value < 0)
                clamp_x = 9'd0;
            else if (x_value > (FRAME_WIDTH - 1))
                clamp_x = FRAME_WIDTH - 1;
            else
                clamp_x = x_value[8:0];
        end
    endfunction

    // -------------------------------------------------------------------------
    // Main control FSM
    // -------------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rst_n) begin
            state             <= ST_CAPTURE;
            x_count           <= 9'd0;
            y_count           <= 8'd0;
            point_count       <= {POINT_W{1'b0}};
            points_to_process <= {POINT_W{1'b0}};
            point_index       <= {POINT_W{1'b0}};
            point_overflow    <= 1'b0;
            clear_theta       <= 5'd0;
            clear_rho         <= {RHO_W{1'b0}};
            theta_index       <= 5'd0;
            vote_theta_latched<= 5'd0;
            vote_rho_latched <= {RHO_W{1'b0}};
            vote_value_reg   <= 8'd0;
            point_x_reg      <= 9'd0;
            point_y_reg      <= 8'd0;
            scan_theta       <= 5'd0;
            scan_rho         <= {RHO_W{1'b0}};
            scan_vote_reg    <= 8'd0;
            best_left_votes  <= 8'd0;
            best_right_votes <= 8'd0;
            best_left_rho    <= 10'sd0;
            best_right_rho   <= 10'sd0;
            best_left_theta  <= 5'd0;
            best_right_theta <= 5'd11;
            lane_valid       <= 1'b0;
            lane_found       <= 2'b00;
            l_xb             <= 9'd0;
            l_xt             <= 9'd0;
            r_xb             <= 9'd0;
            r_xt             <= 9'd0;
        end else begin
            lane_valid <= 1'b0;

            case (state)
                // -------------------------------------------------------------
                // Capture edge coordinates belonging to the selected ROI.
                // -------------------------------------------------------------
                ST_CAPTURE: begin
                    if (s_tvalid && s_tready) begin
                        if (s_tuser) begin
                            point_count    <= {POINT_W{1'b0}};
                            point_overflow <= 1'b0;
                            if (capture_edge) begin
                                edge_points[0] <= {cur_x, cur_y};
                                point_count <= {{(POINT_W-1){1'b0}}, 1'b1};
                            end
                        end else if (capture_edge) begin
                            if (point_count < MAX_POINTS) begin
                                edge_points[point_count] <= {cur_x, cur_y};
                                point_count <= point_count + 1'b1;
                            end else begin
                                point_overflow <= 1'b1;
                            end
                        end

                        // Update raster coordinates after the accepted pixel.
                        if (s_tuser) begin
                            if (s_tlast) begin
                                x_count <= 9'd0;
                                y_count <= 8'd1;
                            end else begin
                                x_count <= 9'd1;
                                y_count <= 8'd0;
                            end
                        end else if (s_tlast) begin
                            x_count <= 9'd0;
                            y_count <= y_count + 1'b1;
                        end else begin
                            x_count <= x_count + 1'b1;
                        end

                        if (frame_end) begin
                            if (s_tuser)
                                points_to_process <= capture_edge ? 1 : 0;
                            else if (capture_edge && (point_count < MAX_POINTS))
                                points_to_process <= point_count + 1'b1;
                            else
                                points_to_process <= point_count;

                            clear_theta <= 5'd0;
                            clear_rho   <= {RHO_W{1'b0}};
                            state       <= ST_CLEAR;
                        end
                    end
                end

                // -------------------------------------------------------------
                // Clear one accumulator cell per clock before processing frame.
                // -------------------------------------------------------------
                ST_CLEAR: begin
                    vote_mem[clear_theta][clear_rho] <= 8'd0;
                    if (clear_rho == (RHO_BINS - 1)) begin
                        clear_rho <= {RHO_W{1'b0}};
                        if (clear_theta == (THETA_COUNT - 1)) begin
                            best_left_votes  <= 8'd0;
                            best_right_votes <= 8'd0;
                            best_left_rho    <= 10'sd0;
                            best_right_rho   <= 10'sd0;
                            best_left_theta  <= 5'd0;
                            best_right_theta <= 5'd11;
                            point_index      <= {POINT_W{1'b0}};
                            theta_index      <= 5'd0;
                            scan_theta       <= 5'd0;
                            scan_rho         <= {RHO_W{1'b0}};
                            if (points_to_process == 0)
                                state <= ST_SCAN_READ;
                            else
                                state <= ST_POINT_READ;
                        end else begin
                            clear_theta <= clear_theta + 1'b1;
                        end
                    end else begin
                        clear_rho <= clear_rho + 1'b1;
                    end
                end

                // Synchronous read of the captured coordinate memory.
                ST_POINT_READ: begin
                    point_x_reg <= edge_points[point_index][16:8];
                    point_y_reg <= edge_points[point_index][7:0];
                    theta_index <= 5'd0;
                    state       <= ST_VOTE_ADDR;
                end

                // Calculate rho for the current point/theta and latch address.
                ST_VOTE_ADDR: begin
                    vote_theta_latched <= theta_index;
                    vote_rho_latched  <= rho_address;
                    state             <= ST_ACC_READ;
                end

                // Synchronous accumulator read.
                ST_ACC_READ: begin
                    vote_value_reg <= vote_mem[vote_theta_latched][vote_rho_latched];
                    state          <= ST_ACC_WRITE;
                end

                // Increment accumulator, then move to next theta / point.
                ST_ACC_WRITE: begin
                    if (vote_value_reg != 8'hFF)
                        vote_mem[vote_theta_latched][vote_rho_latched] <= vote_value_reg + 1'b1;

                    if (theta_index == (THETA_COUNT - 1)) begin
                        theta_index <= 5'd0;
                        if (point_index == (points_to_process - 1'b1)) begin
                            scan_theta <= 5'd0;
                            scan_rho   <= {RHO_W{1'b0}};
                            state      <= ST_SCAN_READ;
                        end else begin
                            point_index <= point_index + 1'b1;
                            state       <= ST_POINT_READ;
                        end
                    end else begin
                        theta_index <= theta_index + 1'b1;
                        state       <= ST_VOTE_ADDR;
                    end
                end

                // Synchronous read of accumulator for peak search.
                ST_SCAN_READ: begin
                    scan_vote_reg <= vote_mem[scan_theta][scan_rho];
                    state         <= ST_SCAN_EVAL;
                end

                // Search the best peak separately in left and right angle ranges.
                ST_SCAN_EVAL: begin
                    if (scan_theta < 11) begin
                        if (scan_vote_reg > best_left_votes) begin
                            best_left_votes <= scan_vote_reg;
                            best_left_rho   <= $signed({1'b0, scan_rho}) - RHO_MAX;
                            best_left_theta <= scan_theta;
                        end
                    end else begin
                        if (scan_vote_reg > best_right_votes) begin
                            best_right_votes <= scan_vote_reg;
                            best_right_rho   <= $signed({1'b0, scan_rho}) - RHO_MAX;
                            best_right_theta <= scan_theta;
                        end
                    end

                    if (scan_rho == (RHO_BINS - 1)) begin
                        scan_rho <= {RHO_W{1'b0}};
                        if (scan_theta == (THETA_COUNT - 1)) begin
                            state <= ST_CALC;
                        end else begin
                            scan_theta <= scan_theta + 1'b1;
                            state <= ST_SCAN_READ;
                        end
                    end else begin
                        scan_rho <= scan_rho + 1'b1;
                        state <= ST_SCAN_READ;
                    end
                end

                // Convert winning polar lines to top/bottom x coordinates.
                ST_CALC: begin
                    lane_found[0] <= (best_left_votes >= MIN_VOTES);
                    lane_found[1] <= (best_right_votes >= MIN_VOTES);

                    if (best_left_votes >= MIN_VOTES) begin
                        l_xt <= clamp_x(line_x_at_y(best_left_rho,
                                                    best_left_theta,
                                                    roi_y_top));
                        l_xb <= clamp_x(line_x_at_y(best_left_rho,
                                                    best_left_theta,
                                                    FRAME_HEIGHT - 1));
                    end else begin
                        l_xt <= 9'd0;
                        l_xb <= 9'd0;
                    end

                    if (best_right_votes >= MIN_VOTES) begin
                        r_xt <= clamp_x(line_x_at_y(best_right_rho,
                                                    best_right_theta,
                                                    roi_y_top));
                        r_xb <= clamp_x(line_x_at_y(best_right_rho,
                                                    best_right_theta,
                                                    FRAME_HEIGHT - 1));
                    end else begin
                        r_xt <= 9'd0;
                        r_xb <= 9'd0;
                    end

                    lane_valid <= 1'b1;
                    point_count <= {POINT_W{1'b0}};
                    state <= ST_CAPTURE;
                end

                default: state <= ST_CAPTURE;
            endcase
        end
    end

endmodule
