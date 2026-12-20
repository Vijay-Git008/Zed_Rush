// canny_front_end.v -- Gaussian -> Sobel -> NMS -> Hysteresis chained on AXI4-Stream.
//   in : 8-bit grayscale pixels          out: 8-bit edge flag (1 = edge)
// Use this as the "edge detector" block in the block design, or test the whole chain
// at once with canny_front_end_tb.v (input frame vs. golden edge map).

`timescale 1ns / 1ps

module canny_front_end #(
    parameter W = 320,
    parameter H = 240,
    parameter HI_TH = 80,
    parameter LO_TH = 40
)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire [7:0]  s_tdata,
    input  wire        s_tvalid,
    output wire        s_tready,
    input  wire        s_tlast,
    input  wire        s_tuser,

    output wire [7:0]  m_tdata,
    output wire        m_tvalid,
    input  wire        m_tready,
    output wire        m_tlast,
    output wire        m_tuser
);

    wire [7:0]  g_data;   wire g_valid, g_ready, g_last, g_user;
    wire [15:0] s2_data;  wire s2_valid, s2_ready, s2_last, s2_user;
    wire [7:0]  n_data;   wire n_valid, n_ready, n_last, n_user;

    gaussian3x3 #(.W(W), .H(H)) u_gauss (
        .clk(clk), .rst_n(rst_n),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready), .s_tlast(s_tlast), .s_tuser(s_tuser),
        .m_tdata(g_data), .m_tvalid(g_valid), .m_tready(g_ready), .m_tlast(g_last), .m_tuser(g_user));

    sobel3x3 #(.W(W), .H(H)) u_sobel (
        .clk(clk), .rst_n(rst_n),
        .s_tdata(g_data), .s_tvalid(g_valid), .s_tready(g_ready), .s_tlast(g_last), .s_tuser(g_user),
        .m_tdata(s2_data), .m_tvalid(s2_valid), .m_tready(s2_ready), .m_tlast(s2_last), .m_tuser(s2_user));

    nms3x3 #(.W(W), .H(H)) u_nms (
        .clk(clk), .rst_n(rst_n),
        .s_tdata(s2_data), .s_tvalid(s2_valid), .s_tready(s2_ready), .s_tlast(s2_last), .s_tuser(s2_user),
        .m_tdata(n_data), .m_tvalid(n_valid), .m_tready(n_ready), .m_tlast(n_last), .m_tuser(n_user));

    hysteresis3x3 #(.W(W), .H(H), .HI_TH(HI_TH), .LO_TH(LO_TH)) u_hyst (
        .clk(clk), .rst_n(rst_n),
        .s_tdata(n_data), .s_tvalid(n_valid), .s_tready(n_ready), .s_tlast(n_last), .s_tuser(n_user),
        .m_tdata(m_tdata), .m_tvalid(m_tvalid), .m_tready(m_tready), .m_tlast(m_tlast), .m_tuser(m_tuser));

endmodule
