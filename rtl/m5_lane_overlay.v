`timescale 1ns/1ps

// M5: grayscale lane overlay and lane-departure warning.
//
// M5 consumes the original grayscale frame, not the M3 edge-map stream.
// The PS/VDMA should replay the original frame after M4 has produced its lane
// endpoints. The AXI4-Stream sidebands are passed through unchanged.
module m5_lane_overlay #(
    parameter integer IMAGE_WIDTH          = 320,
    parameter integer IMAGE_HEIGHT         = 240,
    parameter integer ROI_TOP_Y            = 120,
    parameter integer LINE_WIDTH            = 2,
    parameter integer DEPARTURE_THRESHOLD  = 30
) (
    input  wire         aclk,
    input  wire         aresetn,

    // Lane result from M4. Pulse lane_result_valid for one clock to load it.
    input  wire         lane_result_valid,
    input  wire         left_valid,
    input  wire         right_valid,
    input  wire [8:0]   left_top_x,
    input  wire [8:0]   left_bottom_x,
    input  wire [8:0]   right_top_x,
    input  wire [8:0]   right_bottom_x,

    // Original grayscale input frame.
    input  wire [7:0]   s_axis_tdata,
    input  wire         s_axis_tvalid,
    output wire         s_axis_tready,
    input  wire         s_axis_tuser,
    input  wire         s_axis_tlast,

    // Overlay output frame.
    output wire [7:0]   m_axis_tdata,
    output wire         m_axis_tvalid,
    input  wire         m_axis_tready,
    output wire         m_axis_tuser,
    output wire         m_axis_tlast,

    output reg          departure_warning,
    output reg signed [9:0] departure_offset,
    output reg          frame_done
);

    localparam integer ROW_SPAN = (IMAGE_HEIGHT - 1 > ROI_TOP_Y) ? (IMAGE_HEIGHT - 1 - ROI_TOP_Y) : 1;
    // Q18 reciprocal of ROW_SPAN: 20'sd2204 for ROW_SPAN = 119.
    localparam signed [19:0] INV_ROW_SPAN_Q18 = (ROW_SPAN == 119) ? 20'sd2204 :
                                                ((262144 + ROW_SPAN - 1) / ROW_SPAN);

    reg left_valid_q;
    reg right_valid_q;
    reg [8:0] left_top_x_q;
    reg [8:0] left_bottom_x_q;
    reg [8:0] right_top_x_q;
    reg [8:0] right_bottom_x_q;

    reg signed [20:0] left_step_q18_q;
    reg signed [20:0] right_step_q18_q;
    reg signed [28:0] left_acc_q;
    reg signed [28:0] right_acc_q;

    reg [8:0] x_count;
    reg [7:0] y_count;
    reg [8:0] row_left_x_q;
    reg [8:0] row_right_x_q;

    wire [8:0] pixel_x;
    wire [7:0] pixel_y;
    wire       pixel_fire;
    wire       on_left_line;
    wire       on_right_line;
    wire       draw_lane;

    wire [9:0]        bottom_sum_w   = {1'b0, left_bottom_x} + {1'b0, right_bottom_x};
    wire [8:0]        midpoint_w     = bottom_sum_w[9:1];
    wire signed [9:0] offset_w       = $signed({1'b0, midpoint_w}) - $signed(IMAGE_WIDTH / 2);
    wire [9:0]        abs_offset_w   = offset_w[9] ? (-offset_w) : offset_w;

    wire [7:0]        next_y_w         = pixel_y + 8'd1;
    wire signed [28:0] next_left_acc_w  = left_acc_q + left_step_q18_q;
    wire signed [28:0] next_right_acc_w = right_acc_q + right_step_q18_q;

    assign s_axis_tready = m_axis_tready;
    assign m_axis_tvalid = s_axis_tvalid;
    assign m_axis_tuser  = s_axis_tuser;
    assign m_axis_tlast  = s_axis_tlast;

    assign pixel_x    = s_axis_tuser ? 9'd0 : x_count;
    assign pixel_y    = s_axis_tuser ? 8'd0 : y_count;
    assign pixel_fire = s_axis_tvalid && s_axis_tready;

    assign on_left_line  = left_valid_q && (pixel_y >= ROI_TOP_Y) &&
                           (pixel_x >= row_left_x_q) &&
                           (pixel_x < (row_left_x_q + LINE_WIDTH));
    assign on_right_line = right_valid_q && (pixel_y >= ROI_TOP_Y) &&
                           (pixel_x >= row_right_x_q) &&
                           (pixel_x < (row_right_x_q + LINE_WIDTH));
    assign draw_lane    = on_left_line | on_right_line;
    assign m_axis_tdata = draw_lane ? 8'hFF : s_axis_tdata;

    // Clamp Q18 fixed-point x-coordinate to [0, IMAGE_WIDTH - 1].
    function [8:0] clamp_x_from_q18;
        input signed [28:0] val_q18;
        reg signed [10:0] val_int;
        begin
            val_int = val_q18[28:18];
            if (val_int < 0)
                clamp_x_from_q18 = 9'd0;
            else if (val_int >= IMAGE_WIDTH)
                clamp_x_from_q18 = IMAGE_WIDTH - 1;
            else
                clamp_x_from_q18 = val_int[8:0];
        end
    endfunction

    always @(posedge aclk) begin
        if (!aresetn) begin
            left_valid_q       <= 1'b0;
            right_valid_q      <= 1'b0;
            left_top_x_q       <= 9'd0;
            left_bottom_x_q    <= 9'd0;
            right_top_x_q      <= 9'd0;
            right_bottom_x_q   <= 9'd0;
            left_step_q18_q    <= 21'sd0;
            right_step_q18_q   <= 21'sd0;
            left_acc_q         <= 29'sd0;
            right_acc_q        <= 29'sd0;
            x_count            <= 9'd0;
            y_count            <= 8'd0;
            row_left_x_q       <= 9'd0;
            row_right_x_q      <= 9'd0;
            departure_warning  <= 1'b0;
            departure_offset   <= 10'sd0;
            frame_done         <= 1'b0;
        end else begin
            frame_done <= 1'b0;

            if (lane_result_valid) begin
                left_valid_q     <= left_valid;
                right_valid_q    <= right_valid;
                left_top_x_q     <= left_top_x;
                left_bottom_x_q  <= left_bottom_x;
                right_top_x_q    <= right_top_x;
                right_bottom_x_q <= right_bottom_x;

                left_step_q18_q  <= ($signed({1'b0, left_bottom_x})  - $signed({1'b0, left_top_x}))  * INV_ROW_SPAN_Q18;
                right_step_q18_q <= ($signed({1'b0, right_bottom_x}) - $signed({1'b0, right_top_x})) * INV_ROW_SPAN_Q18;

                if (left_valid && right_valid) begin
                    departure_offset  <= offset_w;
                    departure_warning <= (abs_offset_w > DEPARTURE_THRESHOLD);
                end else begin
                    departure_offset  <= 10'sd0;
                    departure_warning <= 1'b0;
                end
            end

            if (pixel_fire) begin
                if (s_axis_tlast) begin
                    x_count <= 9'd0;
                    y_count <= next_y_w;
                    if (next_y_w == ROI_TOP_Y) begin
                        left_acc_q    <= $signed({2'b00, left_top_x_q, 18'd0});
                        right_acc_q   <= $signed({2'b00, right_top_x_q, 18'd0});
                        row_left_x_q  <= (left_top_x_q >= IMAGE_WIDTH)  ? (IMAGE_WIDTH - 1) : left_top_x_q;
                        row_right_x_q <= (right_top_x_q >= IMAGE_WIDTH) ? (IMAGE_WIDTH - 1) : right_top_x_q;
                    end else if ((next_y_w > ROI_TOP_Y) && (next_y_w < IMAGE_HEIGHT)) begin
                        left_acc_q    <= next_left_acc_w;
                        right_acc_q   <= next_right_acc_w;
                        row_left_x_q  <= clamp_x_from_q18(next_left_acc_w);
                        row_right_x_q <= clamp_x_from_q18(next_right_acc_w);
                    end else begin
                        left_acc_q    <= 29'sd0;
                        right_acc_q   <= 29'sd0;
                        row_left_x_q  <= 9'd0;
                        row_right_x_q <= 9'd0;
                    end
                end else begin
                    x_count <= pixel_x + 9'd1;
                    y_count <= pixel_y;
                end

                if (s_axis_tlast && (pixel_y == IMAGE_HEIGHT - 1))
                    frame_done <= 1'b1;
            end
        end
    end

endmodule
