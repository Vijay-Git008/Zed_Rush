`timescale 1ns / 1ps

// -----------------------------------------------------------------------------
// M5: Lane overlay compositor + simplified lane-departure warning (LDW)
// Target: Zynq-7000 / Vivado, Verilog-2001
//
// Stream convention (kept consistent with the supplied M4 roi_hough.v):
//   s_tuser = start of frame (SOF), asserted on pixel (0,0)
//   s_tlast = end of line (EOL), asserted on the last pixel of each row
//   Coordinates advance only when s_tvalid && s_tready.
//
// Lane coordinate convention (matches M4 outputs):
//   l_xt / r_xt = lane x-coordinate at ROI_Y_TOP
//   l_xb / r_xb = lane x-coordinate at FRAME_HEIGHT-1
//   lane_found[0] = left lane found; lane_found[1] = right lane found
//
// Operation:
//   - Captures M4 lane parameters at the beginning of each frame. Therefore,
//     the parameters produced after frame N are naturally used on frame N+1.
//   - Passes grayscale pixels as RGB888 when no lane is drawn.
//   - Draws the left lane green and right lane cyan when LDW is inactive.
//   - Draws detected lane pixels red when the LDW heuristic is active.
//   - LDW is a simple heuristic: compare the midpoint of the two bottom lane
//     intersections with the horizontal image centre. It is not a production
//     vehicle-position estimator.
//   - Uses cross-multiplication for line proximity; no run-time divider is used.
//   - One-entry output register supports AXI-style backpressure. Data and
//     sideband signals remain stable while m_tvalid && !m_tready.
//
// Important integration note:
//   M4 must finish processing frame N and update its lane outputs before M5
//   accepts SOF for frame N+1. The M4 output registers then remain stable while
//   M5 captures them. The M5 stream uses EOL on s_tlast; if the selected DMA
//   transport uses TLAST only at end-of-frame, add/maintain a line-marker
//   adapter and do not connect the two conventions directly.
// -----------------------------------------------------------------------------

module overlay_ldw #(
    parameter integer FRAME_WIDTH   = 320,
    parameter integer FRAME_HEIGHT  = 240,
    parameter integer ROI_Y_TOP     = 120,
    parameter integer LINE_THICKNESS = 1
)(
    input  wire        clk,
    input  wire        rst_n,       // synchronous, active-low reset

    // AXI4-Stream-style input: original 8-bit grayscale image
    input  wire [7:0]  s_tdata,
    input  wire        s_tvalid,
    input  wire        s_tlast,     // end of line
    input  wire        s_tuser,     // start of frame
    output wire        s_tready,

    // Lane coordinates from M4. Coordinates are sampled at SOF.
    input  wire [8:0]  l_xb,
    input  wire [8:0]  l_xt,
    input  wire [8:0]  r_xb,
    input  wire [8:0]  r_xt,
    input  wire [1:0]  lane_found,  // {right_found, left_found}
    input  wire [8:0]  dep_thresh,  // allowed midpoint offset in pixels

    // AXI4-Stream-style RGB888 output
    output wire [23:0] m_tdata,
    output wire        m_tvalid,
    output wire        m_tlast,
    output wire        m_tuser,
    input  wire        m_tready,

    // Sticky for the current frame; updated when an SOF transfer is accepted.
    output wire        ldw_warn
);

    localparam integer ROI_DY = FRAME_HEIGHT - 1 - ROI_Y_TOP;
    localparam [23:0] LEFT_NORMAL_COLOR  = 24'h00FF00; // green
    localparam [23:0] RIGHT_NORMAL_COLOR = 24'h00FFFF; // cyan
    localparam [23:0] WARNING_COLOR      = 24'hFF0000; // red

    reg [8:0] x_count;
    reg [7:0] y_count;

    reg [8:0] active_l_xb;
    reg [8:0] active_l_xt;
    reg [8:0] active_r_xb;
    reg [8:0] active_r_xt;
    reg [1:0] active_lane_found;
    reg       ldw_warn_reg;

    reg [23:0] m_tdata_reg;
    reg        m_tvalid_reg;
    reg        m_tlast_reg;
    reg        m_tuser_reg;

    wire [8:0] pixel_x;
    wire [7:0] pixel_y;
    wire       left_hit;
    wire       right_hit;
    wire [23:0] overlay_pixel;

    assign pixel_x = s_tuser ? 9'd0 : x_count;
    assign pixel_y = s_tuser ? 8'd0 : y_count;

    // A one-entry elastic output register. When it is full and downstream is
    // not ready, the input is stalled and every output field remains unchanged.
    assign s_tready = (~m_tvalid_reg) | m_tready;

    assign m_tdata  = m_tdata_reg;
    assign m_tvalid = m_tvalid_reg;
    assign m_tlast  = m_tlast_reg;
    assign m_tuser  = m_tuser_reg;
    assign ldw_warn = ldw_warn_reg;

    // Return true when (x,y) is within LINE_THICKNESS pixels horizontally of
    // the line joining (xt, ROI_Y_TOP) and (xb, FRAME_HEIGHT-1).
    // Cross multiplication avoids a run-time divide:
    // |(x-xt)*ROI_DY - (xb-xt)*(y-ROI_Y_TOP)| <= thickness*ROI_DY.
    function line_hit_fn;
        input [8:0] x;
        input [7:0] y;
        input [8:0] xt;
        input [8:0] xb;
        integer dx_total;
        integer x_offset;
        integer y_offset;
        integer cross_value;
        integer threshold_value;
        begin
            line_hit_fn = 1'b0;
            if ((ROI_DY > 0) && (y >= ROI_Y_TOP) &&
                (y < FRAME_HEIGHT) && (x < FRAME_WIDTH)) begin
                // Widen before subtracting so negative differences are retained.
                dx_total = $signed({1'b0, xb}) - $signed({1'b0, xt});
                x_offset = $signed({1'b0, x})  - $signed({1'b0, xt});
                y_offset = y - ROI_Y_TOP;
                cross_value = (x_offset * ROI_DY) - (dx_total * y_offset);
                if (cross_value < 0)
                    cross_value = -cross_value;
                threshold_value = LINE_THICKNESS * ROI_DY;
                line_hit_fn = (cross_value <= threshold_value);
            end
        end
    endfunction

    assign left_hit = active_lane_found[0] &&
                      line_hit_fn(pixel_x, pixel_y, active_l_xt, active_l_xb);
    assign right_hit = active_lane_found[1] &&
                       line_hit_fn(pixel_x, pixel_y, active_r_xt, active_r_xb);

    // Original grayscale pixel is replicated into R, G and B. Lane pixels are
    // overlaid with a visible colour; warning mode changes detected lines red.
    assign overlay_pixel =
        (ldw_warn_reg && (left_hit || right_hit)) ? WARNING_COLOR :
        (left_hit  ? LEFT_NORMAL_COLOR  :
        (right_hit ? RIGHT_NORMAL_COLOR : {s_tdata, s_tdata, s_tdata}));

    // Signed absolute offset of the lane midpoint from the image centre.
    // The decision is made only when both lane boundaries are available.
    function compute_ldw;
        input [8:0] left_bottom;
        input [8:0] right_bottom;
        input [1:0] found;
        input [8:0] threshold;
        integer midpoint;
        integer offset;
        begin
            compute_ldw = 1'b0;
            if (found == 2'b11) begin
                midpoint = ({1'b0, left_bottom} + {1'b0, right_bottom}) >> 1;
                offset = midpoint - (FRAME_WIDTH / 2);
                if (offset < 0)
                    offset = -offset;
                compute_ldw = (offset > threshold);
            end
        end
    endfunction

    // Sequential stream processing and frame-coordinate tracking.
    // Synchronous active-low reset, as required by the project convention.
    always @(posedge clk) begin
        if (!rst_n) begin
            x_count           <= 9'd0;
            y_count           <= 8'd0;
            active_l_xb       <= 9'd0;
            active_l_xt       <= 9'd0;
            active_r_xb       <= 9'd0;
            active_r_xt       <= 9'd0;
            active_lane_found <= 2'b00;
            ldw_warn_reg      <= 1'b0;
            m_tdata_reg       <= 24'd0;
            m_tvalid_reg      <= 1'b0;
            m_tlast_reg       <= 1'b0;
            m_tuser_reg       <= 1'b0;
        end else if (s_tready) begin
            // Output register is replaced only when it can accept a new item.
            m_tvalid_reg <= s_tvalid;

            if (s_tvalid) begin
                m_tdata_reg  <= overlay_pixel;
                m_tlast_reg  <= s_tlast;
                m_tuser_reg  <= s_tuser;

                // New frame: use the lane estimates completed by M4 for the
                // preceding frame. These parameters remain fixed for this frame.
                if (s_tuser) begin
                    active_l_xb       <= l_xb;
                    active_l_xt       <= l_xt;
                    active_r_xb       <= r_xb;
                    active_r_xt       <= r_xt;
                    active_lane_found <= lane_found;
                    ldw_warn_reg      <= compute_ldw(l_xb, r_xb,
                                                     lane_found, dep_thresh);
                end

                // Advance coordinates only on an accepted input transfer.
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
                    if (pixel_y == (FRAME_HEIGHT - 1))
                        y_count <= 8'd0;
                    else
                        y_count <= pixel_y + 1'b1;
                end else begin
                    x_count <= pixel_x + 1'b1;
                    y_count <= pixel_y;
                end
            end
        end
    end

endmodule
