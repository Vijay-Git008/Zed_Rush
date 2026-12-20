`timescale 1ns/1ps
// Captures genuine XSim VCD waveforms for M1, M2, M3a, M3b, M4, and M5
// using a compact 320x240 synthetic lane input with active ROI/edge pixels.
module tb_vcd_m1_m5;
    reg clk = 1'b0;
    always #5 clk = ~clk; // 100 MHz
    reg rst_n = 1'b0;

    // --- M1-M3 (Canny) compact 16x8 live window for crystal-clear waveform ---
    localparam CW = 16, CH = 8;
    reg [7:0]  c_tdata = 0; reg c_tvalid = 0, c_tlast = 0, c_tuser = 0;
    wire       g_sready, g_tvalid, g_tlast, g_tuser; wire [7:0] g_tdata;
    wire       s_sready, s_tvalid, s_tlast, s_tuser; wire [15:0] s_tdata;
    wire       n_sready, n_tvalid, n_tlast, n_tuser; wire [7:0] n_tdata;
    wire       h_sready, h_tvalid, h_tlast, h_tuser; wire [7:0] h_tdata;

    gaussian3x3 #(.W(CW), .H(CH)) u_m1 (
        .clk(clk), .rst_n(rst_n),
        .s_tdata(c_tdata), .s_tvalid(c_tvalid), .s_tready(g_sready), .s_tlast(c_tlast), .s_tuser(c_tuser),
        .m_tdata(g_tdata), .m_tvalid(g_tvalid), .m_tready(s_sready), .m_tlast(g_tlast), .m_tuser(g_tuser));

    sobel3x3 #(.W(CW), .H(CH)) u_m2 (
        .clk(clk), .rst_n(rst_n),
        .s_tdata(g_tdata), .s_tvalid(g_tvalid), .s_tready(s_sready), .s_tlast(g_tlast), .s_tuser(g_tuser),
        .m_tdata(s_tdata), .m_tvalid(s_tvalid), .m_tready(n_sready), .m_tlast(s_tlast), .m_tuser(s_tuser));

    nms3x3 #(.W(CW), .H(CH)) u_m3a (
        .clk(clk), .rst_n(rst_n),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(n_sready), .s_tlast(s_tlast), .s_tuser(s_tuser),
        .m_tdata(n_tdata), .m_tvalid(n_tvalid), .m_tready(h_sready), .m_tlast(n_tlast), .m_tuser(n_tuser));

    hysteresis3x3 #(.W(CW), .H(CH), .HI_TH(80), .LO_TH(40)) u_m3b (
        .clk(clk), .rst_n(rst_n),
        .s_tdata(n_tdata), .s_tvalid(n_tvalid), .s_tready(h_sready), .s_tlast(n_tlast), .s_tuser(n_tuser),
        .m_tdata(h_tdata), .m_tvalid(h_tvalid), .m_tready(1'b1), .m_tlast(h_tlast), .m_tuser(h_tuser));

    // --- M4 (Hough) compact waveform (shows vote_en, state, frame_done, endpoints) ---
    reg [7:0] m4_tdata = 0; reg m4_tvalid = 0, m4_tuser = 0, m4_tlast = 0;
    wire      m4_tready, m4_mtvalid, m4_mtuser, m4_mtlast, m4_done, m4_busy;
    wire [7:0] m4_mtdata;
    wire m4_lv, m4_rv;
    wire [8:0] m4_lt, m4_lb, m4_rt, m4_rb;
    wire [5:0] m4_lth, m4_rth;
    wire [9:0] m4_lrho, m4_rrho, m4_lvotes, m4_rvotes;

    m4_hough_lane_detector #(
        .IMAGE_WIDTH(16), .IMAGE_HEIGHT(8), .ROI_TOP_Y(4),
        .ROI_TOP_LEFT_X(4), .ROI_TOP_RIGHT_X(12),
        .RHO_BINS(32), .RHO_OFFSET(16), .MIN_VOTES(2)
    ) u_m4 (
        .aclk(clk), .aresetn(rst_n),
        .s_axis_tdata(m4_tdata), .s_axis_tvalid(m4_tvalid), .s_axis_tready(m4_tready),
        .s_axis_tuser(m4_tuser), .s_axis_tlast(m4_tlast),
        .m_axis_tdata(m4_mtdata), .m_axis_tvalid(m4_mtvalid), .m_axis_tready(1'b1),
        .m_axis_tuser(m4_mtuser), .m_axis_tlast(m4_mtlast),
        .frame_done(m4_done), .busy(m4_busy),
        .left_valid(m4_lv), .right_valid(m4_rv),
        .left_top_x(m4_lt), .left_bottom_x(m4_lb),
        .right_top_x(m4_rt), .right_bottom_x(m4_rb),
        .left_theta_idx(m4_lth), .right_theta_idx(m4_rth),
        .left_rho_bin(m4_lrho), .right_rho_bin(m4_rrho),
        .left_peak_votes(m4_lvotes), .right_peak_votes(m4_rvotes)
    );

    // --- M5 (Overlay) compact waveform ---
    reg m5_lrv = 0; reg [7:0] m5_tdata = 8'h20; reg m5_tvalid = 0, m5_tuser = 0, m5_tlast = 0;
    wire m5_tready, m5_mtvalid, m5_mtuser, m5_mtlast, m5_warn, m5_done;
    wire [7:0] m5_mtdata;
    wire signed [9:0] m5_off;

    m5_lane_overlay #(
        .IMAGE_WIDTH(320), .IMAGE_HEIGHT(240), .ROI_TOP_Y(120),
        .LINE_WIDTH(2), .DEPARTURE_THRESHOLD(30)
    ) u_m5 (
        .aclk(clk), .aresetn(rst_n),
        .lane_result_valid(m5_lrv),
        .left_valid(1'b1), .right_valid(1'b1),
        .left_top_x(9'd100), .left_bottom_x(9'd0),
        .right_top_x(9'd220), .right_bottom_x(9'd319),
        .s_axis_tdata(m5_tdata), .s_axis_tvalid(m5_tvalid), .s_axis_tready(m5_tready),
        .s_axis_tuser(m5_tuser), .s_axis_tlast(m5_tlast),
        .m_axis_tdata(m5_mtdata), .m_axis_tvalid(m5_mtvalid), .m_axis_tready(1'b1),
        .m_axis_tuser(m5_mtuser), .m_axis_tlast(m5_mtlast),
        .departure_warning(m5_warn), .departure_offset(m5_off), .frame_done(m5_done)
    );

    integer x, y;
    initial begin
        $dumpfile("all_modules.vcd");
        $dumpvars(1, clk, rst_n,
                  c_tdata, c_tvalid, g_sready, c_tlast, c_tuser,
                  g_tdata, g_tvalid, g_tlast, g_tuser,
                  s_tdata, s_tvalid, s_tlast, s_tuser,
                  n_tdata, n_tvalid, n_tlast, n_tuser,
                  h_tdata, h_tvalid, h_tlast, h_tuser,
                  m4_tdata, m4_tvalid, m4_tready, m4_tuser, m4_tlast,
                  m4_done, m4_busy, m4_lv, m4_rv, m4_lt, m4_lb, m4_rt, m4_rb,
                  m5_lrv, m5_tdata, m5_tvalid, m5_tuser, m5_tlast,
                  m5_mtdata, m5_mtvalid, m5_warn, m5_off, m5_done);
        $dumpvars(1, u_m4.state, u_m4.roi_pixel, u_m4.vote_en_next, u_m4.coord_step);

        repeat (4) @(posedge clk);
        @(negedge clk); rst_n = 1'b1;

        // Pulse M5 lane_result_valid
        @(negedge clk); m5_lrv = 1'b1;
        @(negedge clk); m5_lrv = 1'b0;

        // Wait M4 clear
        wait (m4_tready === 1'b1);

        // Drive M1-M3 + M4 simultaneously with bright vertical/diagonal lane edges
        for (y = 0; y < CH; y = y + 1) begin
            for (x = 0; x < CW; x = x + 1) begin
                @(negedge clk);
                c_tdata  = ((x == 4) || (x == 5) || (x == 11) || (x == 12)) ? 8'hE0 : 8'h20;
                c_tvalid = 1'b1;
                c_tuser  = (x == 0 && y == 0);
                c_tlast  = (x == CW - 1);
                m4_tdata  = ((y >= 4) && ((x == 4 - (y-4)) || (x == 12 + (y-4)))) ? 8'hFF : 8'h00;
                m4_tvalid = 1'b1;
                m4_tuser  = (x == 0 && y == 0);
                m4_tlast  = (x == CW - 1);
                @(posedge clk);
            end
        end
        @(negedge clk);
        c_tvalid = 1'b0; c_tuser = 1'b0; c_tlast = 1'b0;
        m4_tvalid = 1'b0; m4_tuser = 1'b0; m4_tlast = 1'b0;

        // Drive M5 active overlay window around row 120 (fast skip via 120 EOL pulses)
        for (y = 0; y < 122; y = y + 1) begin
            @(negedge clk);
            m5_tdata  = (y >= 120) ? 8'h20 : 8'h20;
            m5_tvalid = 1'b1;
            m5_tuser  = (y == 0);
            m5_tlast  = 1'b1;
            @(posedge clk);
        end
        // Row 122 pixels 95..105 (crosses left overlay line!)
        for (x = 0; x < 110; x = x + 1) begin
            @(negedge clk);
            m5_tdata  = 8'h20;
            m5_tvalid = 1'b1;
            m5_tuser  = 1'b0;
            m5_tlast  = 1'b0;
            @(posedge clk);
        end
        @(negedge clk); m5_tvalid = 1'b0;

        // Let M4 finish ST_FLUSH -> ST_SCAN -> ST_REDUCE -> ST_COORD -> frame_done
        repeat (180) @(posedge clk);
        $display("VCD capture complete: m4_done=%0d m4_busy=%0d m5_off=%0d", m4_done, m4_busy, m5_off);
        $finish;
    end
endmodule
