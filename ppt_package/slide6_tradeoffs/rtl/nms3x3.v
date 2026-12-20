// nms3x3.v -- Module 3a: Canny non-maximum suppression.
//   in : 16-bit {6'b0, dir[1:0], mag[7:0]} from the Sobel module
//   out: 8-bit magnitude, kept only where the pixel is a local maximum across its edge
//
// Same maths as golden_model.nms():
//   dir 0 compares left/right, 1 compares up-left/down-right,
//   2 compares up/down,        3 compares up-right/down-left.
//   keep if  centre >  first neighbour  AND  centre >= second neighbour
//   (strict on one side so a flat ridge does not make two parallel edges)
// Borders: pixels outside the image count as 0. 0 DSP48.

`timescale 1ns / 1ps

module nms3x3 #(
    parameter W = 320,
    parameter H = 240
)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire [15:0] s_tdata,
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
    wire [9:0]  p00, p01, p02, p10, p11, p12, p20, p21, p22;

    win3x3 #(.W(W), .H(H), .DW(10), .REPL(0)) core (
        .clk(clk), .rst_n(rst_n),
        .s_tdata(s_tdata[9:0]), .s_tvalid(s_tvalid), .s_tready(s_tready), .ce(ce),
        .win_valid(wv), .win_user(wu), .win_last(wl),
        .p00(p00), .p01(p01), .p02(p02),
        .p10(p10), .p11(p11), .p12(p12),
        .p20(p20), .p21(p21), .p22(p22)
    );

    wire [7:0] ul = p00[7:0], up = p01[7:0], ur = p02[7:0];
    wire [7:0] lf = p10[7:0], c  = p11[7:0], rt = p12[7:0];
    wire [7:0] dl = p20[7:0], dn = p21[7:0], dr = p22[7:0];
    wire [1:0] dir = p11[9:8];                       // direction of the centre pixel

    wire k0 = (c > lf) & (c >= rt);
    wire k1 = (c > ul) & (c >= dr);
    wire k2 = (c > up) & (c >= dn);
    wire k3 = (c > ur) & (c >= dl);
    wire keep = (dir == 2'd0) ? k0 :
                (dir == 2'd1) ? k1 :
                (dir == 2'd2) ? k2 : k3;

    always @(posedge clk) begin
        if (!rst_n) begin
            m_tvalid <= 1'b0;  m_tdata <= 8'd0;  m_tlast <= 1'b0;  m_tuser <= 1'b0;
        end else if (ce) begin
            m_tvalid <= wv;
            m_tdata  <= keep ? c : 8'd0;
            m_tlast  <= wl;
            m_tuser  <= wu;
        end
    end

endmodule
