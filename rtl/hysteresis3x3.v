// hysteresis3x3.v -- Module 3b: single-pass 3x3 dual-threshold hysteresis.
//   in : 8-bit NMS output
//   out: 8-bit edge flag (8'd1 = edge, 8'd0 = not an edge)
//
// Same maths as golden_model.hysteresis():
//   strong = value >= HI_TH
//   weak   = value >= LO_TH and not strong
//   edge   = strong, OR (weak AND at least one of the 8 neighbours is strong)
// Borders: pixels outside the image count as 0. 0 DSP48.
// HI_TH / LO_TH must equal the values in golden_model.py (default 80 / 40).

`timescale 1ns / 1ps

module hysteresis3x3 #(
    parameter W     = 320,
    parameter H     = 240,
    parameter HI_TH = 80,
    parameter LO_TH = 40
)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire [7:0]  s_tdata,
    input  wire        s_tvalid,
    output wire        s_tready,
    input  wire        s_tlast,        // not used
    input  wire        s_tuser,        // not used

    output reg  [7:0]  m_tdata,
    output reg         m_tvalid,
    input  wire        m_tready,
    output reg         m_tlast,
    output reg         m_tuser
);

    wire ce = ~m_tvalid | m_tready;

    wire        wv, wu, wl;
    wire [7:0]  p00, p01, p02, p10, p11, p12, p20, p21, p22;

    win3x3 #(.W(W), .H(H), .DW(8), .REPL(0)) core (
        .clk(clk), .rst_n(rst_n),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready), .ce(ce),
        .win_valid(wv), .win_user(wu), .win_last(wl),
        .p00(p00), .p01(p01), .p02(p02),
        .p10(p10), .p11(p11), .p12(p12),
        .p20(p20), .p21(p21), .p22(p22)
    );

    wire nb_strong = (p00 >= HI_TH) | (p01 >= HI_TH) | (p02 >= HI_TH) |
                     (p10 >= HI_TH) |                  (p12 >= HI_TH) |
                     (p20 >= HI_TH) | (p21 >= HI_TH) | (p22 >= HI_TH);
    wire c_strong = (p11 >= HI_TH);
    wire c_weak   = (p11 >= LO_TH) & ~c_strong;
    wire is_edge  = c_strong | (c_weak & nb_strong);

    always @(posedge clk) begin
        if (!rst_n) begin
            m_tvalid <= 1'b0;  m_tdata <= 8'd0;  m_tlast <= 1'b0;  m_tuser <= 1'b0;
        end else if (ce) begin
            m_tvalid <= wv;
            m_tdata  <= {7'b0000000, is_edge};
            m_tlast  <= wl;
            m_tuser  <= wu;
        end
    end

endmodule
