`timescale 1ns/1ps

module adas_pipeline_top #(
    parameter integer IMAGE_WIDTH         = 320,
    parameter integer IMAGE_HEIGHT        = 240,
    parameter integer HI_TH               = 80,
    parameter integer LO_TH               = 40,
    parameter integer ROI_TOP_Y           = 120,
    parameter integer ROI_TOP_LEFT_X      = 100,
    parameter integer ROI_TOP_RIGHT_X     = 220,
    parameter integer RHO_BINS            = 736,
    parameter integer RHO_OFFSET          = 320,
    parameter integer MIN_VOTES           = 20,
    parameter integer LINE_WIDTH          = 2,
    parameter integer DEPARTURE_THRESHOLD = 30
) (
    input  wire        aclk,
    input  wire        aresetn,

    // Mode select: 0 = run Canny + M4 on incoming grayscale, output edge map
    //              1 = replay buffered grayscale through M5 lane overlay
    input  wire        mode_overlay_replay,

    // AXI4-Stream slave (8-bit grayscale from VDMA MM2S)
    input  wire [7:0]  s_axis_tdata,
    input  wire        s_axis_tvalid,
    output wire        s_axis_tready,
    input  wire        s_axis_tuser,
    input  wire        s_axis_tlast,

    // AXI4-Stream master (8-bit edge map or overlaid grayscale to VDMA S2MM)
    output wire [7:0]  m_axis_tdata,
    output wire        m_axis_tvalid,
    input  wire        m_axis_tready,
    output wire        m_axis_tuser,
    output wire        m_axis_tlast,

    // Status / LDW sidebands for LEDs or AXI GPIO
    output wire        m4_frame_done,
    output wire        m4_busy,
    output wire        m5_frame_done,
    output wire        departure_warning,
    output wire signed [9:0] departure_offset
);

    localparam integer FRAME_PIXELS = IMAGE_WIDTH * IMAGE_HEIGHT;

    // -------------------------------------------------------------------------
    // 1. Original grayscale frame buffer (for M5 replay after M4 finishes)
    // -------------------------------------------------------------------------
    (* ram_style = "block" *) reg [7:0] gray_fb [0:FRAME_PIXELS-1];
    reg [16:0] wr_addr;
    reg [16:0] rd_addr;
    reg [7:0]  rd_gray_q;

    // Forward declarations for M5 replay handshake used by gray_fb reader
    reg  [16:0] replay_cnt;
    reg  [8:0]  replay_x;
    reg         replay_active;
    reg         replay_done;
    reg         mode_overlay_replay_d;
    wire        replay_start = mode_overlay_replay && !mode_overlay_replay_d;
    wire        m5_s_tvalid  = mode_overlay_replay && replay_active;
    wire        m5_s_tready;

    // Internal 1-cycle completion pulses from M4 and M5
    wire        m4_done_pulse;
    wire        m5_done_pulse;
    reg         m4_done_sticky;
    reg         m5_done_sticky;

    assign m4_frame_done = m4_done_sticky;
    assign m5_frame_done = m5_done_sticky;

    wire        cap_fire      = (!mode_overlay_replay) && s_axis_tvalid && s_axis_tready;
    wire [16:0] gray_fb_waddr = s_axis_tuser ? 17'd0 : wr_addr;
    wire        gray_fb_re    = replay_start || (mode_overlay_replay && m5_s_tvalid && m5_s_tready);
    wire [16:0] gray_fb_raddr = replay_start ? 17'd0 : rd_addr;

    // Dedicated SDP BRAM block (no reset on rd_gray_q or gray_fb for clean RAMB36 inference)
    always @(posedge aclk) begin
        if (cap_fire) begin
            gray_fb[gray_fb_waddr] <= s_axis_tdata;
        end
        if (gray_fb_re) begin
            rd_gray_q <= gray_fb[gray_fb_raddr];
        end
    end

    always @(posedge aclk) begin
        if (!aresetn) begin
            wr_addr               <= 17'd0;
            rd_addr               <= 17'd0;
            mode_overlay_replay_d <= 1'b0;
            m4_done_sticky        <= 1'b0;
            m5_done_sticky        <= 1'b0;
        end else begin
            mode_overlay_replay_d <= mode_overlay_replay;

            // Sticky completion flags for safe ARM AXI-GPIO polling
            if (!mode_overlay_replay && cap_fire && s_axis_tuser) begin
                m4_done_sticky <= 1'b0;
            end else if (m4_done_pulse) begin
                m4_done_sticky <= 1'b1;
            end

            if (!mode_overlay_replay) begin
                m5_done_sticky <= 1'b0;
            end else if (m5_done_pulse) begin
                m5_done_sticky <= 1'b1;
            end

            if (cap_fire) begin
                wr_addr <= s_axis_tuser ? 17'd1 :
                           (wr_addr == FRAME_PIXELS - 1) ? 17'd0 : (wr_addr + 17'd1);
            end

            // Pre-fetch pixel 0 on mode_overlay_replay 0->1 edge to eliminate
            // 1-pixel stale lead-in on rd_gray_q.
            if (replay_start) begin
                rd_addr <= 17'd1;
            end else if (mode_overlay_replay && m5_s_tvalid && m5_s_tready) begin
                rd_addr <= (rd_addr == FRAME_PIXELS - 1) ? 17'd0 : (rd_addr + 17'd1);
            end else if (!mode_overlay_replay) begin
                rd_addr <= 17'd0;
            end
        end
    end

    // -------------------------------------------------------------------------
    // 2. M1-M3: Canny front-end (active in mode 0)
    // -------------------------------------------------------------------------
    wire [7:0] edge_tdata;
    wire       edge_tvalid, edge_tready, edge_tuser, edge_tlast;

    wire canny_s_tvalid = (!mode_overlay_replay) && s_axis_tvalid;
    wire canny_s_tready;

    canny_front_end #(
        .W(IMAGE_WIDTH),
        .H(IMAGE_HEIGHT),
        .HI_TH(HI_TH),
        .LO_TH(LO_TH)
    ) u_canny (
        .clk      (aclk),
        .rst_n    (aresetn),
        .s_tdata  (s_axis_tdata),
        .s_tvalid (canny_s_tvalid),
        .s_tready (canny_s_tready),
        .s_tlast  (s_axis_tlast),
        .s_tuser  (s_axis_tuser),
        .m_tdata  (edge_tdata),
        .m_tvalid (edge_tvalid),
        .m_tready (edge_tready),
        .m_tlast  (edge_tlast),
        .m_tuser  (edge_tuser)
    );

    // -------------------------------------------------------------------------
    // 3. M4: ROI + Hough lane detector (consumes Canny edge stream)
    // -------------------------------------------------------------------------
    wire [7:0] m4_m_tdata;
    wire       m4_m_tvalid, m4_m_tready, m4_m_tuser, m4_m_tlast;

    wire       left_valid, right_valid;
    wire [8:0] left_top_x, left_bottom_x, right_top_x, right_bottom_x;

    m4_hough_lane_detector #(
        .IMAGE_WIDTH     (IMAGE_WIDTH),
        .IMAGE_HEIGHT    (IMAGE_HEIGHT),
        .ROI_TOP_Y       (ROI_TOP_Y),
        .ROI_TOP_LEFT_X  (ROI_TOP_LEFT_X),
        .ROI_TOP_RIGHT_X (ROI_TOP_RIGHT_X),
        .RHO_BINS        (RHO_BINS),
        .RHO_OFFSET      (RHO_OFFSET),
        .MIN_VOTES       (MIN_VOTES)
    ) u_m4 (
        .aclk             (aclk),
        .aresetn          (aresetn),
        .s_axis_tdata     (edge_tdata),
        .s_axis_tvalid    (edge_tvalid),
        .s_axis_tready    (edge_tready),
        .s_axis_tuser     (edge_tuser),
        .s_axis_tlast     (edge_tlast),
        .m_axis_tdata     (m4_m_tdata),
        .m_axis_tvalid    (m4_m_tvalid),
        .m_axis_tready    (m4_m_tready),
        .m_axis_tuser     (m4_m_tuser),
        .m_axis_tlast     (m4_m_tlast),
        .frame_done       (m4_done_pulse),
        .busy             (m4_busy),
        .left_valid       (left_valid),
        .right_valid      (right_valid),
        .left_top_x       (left_top_x),
        .left_bottom_x    (left_bottom_x),
        .right_top_x      (right_top_x),
        .right_bottom_x   (right_bottom_x),
        .left_theta_idx   (),
        .right_theta_idx  (),
        .left_rho_bin     (),
        .right_rho_bin    (),
        .left_peak_votes  (),
        .right_peak_votes ()
    );

    // -------------------------------------------------------------------------
    // 4. M5: Grayscale lane overlay + LDW (active in mode 1)
    // -------------------------------------------------------------------------
    wire        m5_s_tuser  = (replay_cnt == 17'd0);
    wire        m5_s_tlast  = (replay_x == (IMAGE_WIDTH - 1));

    wire [7:0]  m5_m_tdata;
    wire        m5_m_tvalid, m5_m_tready, m5_m_tuser, m5_m_tlast;

    always @(posedge aclk) begin
        if (!aresetn) begin
            replay_cnt    <= 17'd0;
            replay_x      <= 9'd0;
            replay_active <= 1'b0;
            replay_done   <= 1'b0;
        end else if (mode_overlay_replay) begin
            // Single-shot replay: emit exactly one 320x240 frame per 0->1 toggle.
            if (replay_start) begin
                replay_cnt    <= 17'd0;
                replay_x      <= 9'd0;
                replay_active <= 1'b1;
                replay_done   <= 1'b0;
            end else if (m5_s_tvalid && m5_s_tready) begin
                if (replay_cnt == FRAME_PIXELS - 1) begin
                    replay_cnt    <= 17'd0;
                    replay_x      <= 9'd0;
                    replay_active <= 1'b0;
                    replay_done   <= 1'b1;
                end else begin
                    replay_cnt <= replay_cnt + 17'd1;
                    replay_x   <= (replay_x == IMAGE_WIDTH - 1) ? 9'd0 : (replay_x + 9'd1);
                end
            end else if (replay_done) begin
                replay_active <= 1'b0;
            end
        end else begin
            replay_cnt    <= 17'd0;
            replay_x      <= 9'd0;
            replay_active <= 1'b0;
            replay_done   <= 1'b0;
        end
    end

    m5_lane_overlay #(
        .IMAGE_WIDTH         (IMAGE_WIDTH),
        .IMAGE_HEIGHT        (IMAGE_HEIGHT),
        .ROI_TOP_Y           (ROI_TOP_Y),
        .LINE_WIDTH          (LINE_WIDTH),
        .DEPARTURE_THRESHOLD (DEPARTURE_THRESHOLD)
    ) u_m5 (
        .aclk              (aclk),
        .aresetn           (aresetn),
        .lane_result_valid (m4_done_pulse),
        .left_valid        (left_valid),
        .right_valid       (right_valid),
        .left_top_x        (left_top_x),
        .left_bottom_x     (left_bottom_x),
        .right_top_x       (right_top_x),
        .right_bottom_x    (right_bottom_x),
        .s_axis_tdata      (rd_gray_q),
        .s_axis_tvalid     (m5_s_tvalid),
        .s_axis_tready     (m5_s_tready),
        .s_axis_tuser      (m5_s_tuser),
        .s_axis_tlast      (m5_s_tlast),
        .m_axis_tdata      (m5_m_tdata),
        .m_axis_tvalid     (m5_m_tvalid),
        .m_axis_tready     (m5_m_tready),
        .m_axis_tuser      (m5_m_tuser),
        .m_axis_tlast      (m5_m_tlast),
        .departure_warning (departure_warning),
        .departure_offset  (departure_offset),
        .frame_done        (m5_done_pulse)
    );

    // -------------------------------------------------------------------------
    // 5. Output AXI4-Stream mux
    // -------------------------------------------------------------------------
    assign s_axis_tready = mode_overlay_replay ? 1'b0 : canny_s_tready;

    assign m_axis_tdata  = mode_overlay_replay ? m5_m_tdata  : m4_m_tdata;
    assign m_axis_tvalid = mode_overlay_replay ? m5_m_tvalid : m4_m_tvalid;
    assign m_axis_tuser  = mode_overlay_replay ? m5_m_tuser  : m4_m_tuser;
    assign m_axis_tlast  = mode_overlay_replay ? m5_m_tlast  : m4_m_tlast;

    assign m4_m_tready   = mode_overlay_replay ? 1'b0 : m_axis_tready;
    assign m5_m_tready   = mode_overlay_replay ? m_axis_tready : 1'b0;

endmodule
