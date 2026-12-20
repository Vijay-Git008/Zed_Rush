// sobel3x3.v -- Module 2: Sobel gradient magnitude + direction.
//   in : 8-bit Gaussian output
//   out: 16-bit {6'b0, dir[1:0], mag[7:0]}   (16 bits so the stream width is a byte multiple)
//
// Same maths as golden_model.sobel():
//   Gx = right column - left column, Gy = bottom row - top row  (weights 1 2 1)
//   mag = min((|Gx| + |Gy|) >> 2, 255)
//   dir (4 bins, no atan):  0 = |Gy|*8 <= |Gx|*3        gradient horizontal -> compare left/right
//                           2 = |Gy|*2 >= |Gx|*5        gradient vertical   -> compare up/down
//                           1 = same sign of Gx,Gy      diagonal "\"
//                           3 = opposite signs          diagonal "/"
// Borders: edge pixels replicated. Two pipeline stages after the window, 0 DSP48.

`timescale 1ns / 1ps

module sobel3x3 #(
    parameter W = 320,
    parameter H = 240
)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire [7:0]  s_tdata,
    input  wire        s_tvalid,
    output wire        s_tready,
    input  wire        s_tlast,        // not used (module counts pixels itself)
    input  wire        s_tuser,        // not used

    output reg  [15:0] m_tdata,
    output reg         m_tvalid,
    input  wire        m_tready,
    output reg         m_tlast,
    output reg         m_tuser
);

    wire ce = ~m_tvalid | m_tready;

    wire        wv, wu, wl;
    wire [7:0]  p00, p01, p02, p10, p11, p12, p20, p21, p22;

    win3x3 #(.W(W), .H(H), .DW(8), .REPL(1)) core (
        .clk(clk), .rst_n(rst_n),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready), .ce(ce),
        .win_valid(wv), .win_user(wu), .win_last(wl),
        .p00(p00), .p01(p01), .p02(p02),
        .p10(p10), .p11(p11), .p12(p12),
        .p20(p20), .p21(p21), .p22(p22)
    );

    // ---- stage A: gradients (12-bit two's complement) ----
    wire [9:0]  pos_x = {2'b00, p02} + {1'b0, p12, 1'b0} + {2'b00, p22};
    wire [9:0]  neg_x = {2'b00, p00} + {1'b0, p10, 1'b0} + {2'b00, p20};
    wire [9:0]  pos_y = {2'b00, p20} + {1'b0, p21, 1'b0} + {2'b00, p22};
    wire [9:0]  neg_y = {2'b00, p00} + {1'b0, p01, 1'b0} + {2'b00, p02};
    wire [11:0] gx    = {2'b00, pos_x} - {2'b00, neg_x};
    wire [11:0] gy    = {2'b00, pos_y} - {2'b00, neg_y};

    reg [11:0] gx_r, gy_r;
    reg        v2, u2, l2;

    // ---- stage B: magnitude and direction (from the registered gradients) ----
    wire [11:0] ax = gx_r[11] ? (~gx_r + 12'd1) : gx_r;
    wire [11:0] ay = gy_r[11] ? (~gy_r + 12'd1) : gy_r;
    wire [11:0] sum = ax + ay;
    wire [9:0]  mag10 = sum[11:2];                                 // (|Gx|+|Gy|) >> 2
    wire [7:0]  mag   = (mag10[9:8] != 2'b00) ? 8'd255 : mag10[7:0];

    wire [14:0] ay8 = {ay, 3'b000};                                // |Gy| * 8
    wire [14:0] ax3 = {3'b000, ax} + {2'b00, ax, 1'b0};            // |Gx| * 3
    wire [14:0] ay2 = {2'b00, ay, 1'b0};                           // |Gy| * 2
    wire [14:0] ax5 = {3'b000, ax} + {1'b0, ax, 2'b00};            // |Gx| * 5
    wire        d0   = (ay8 <= ax3);
    wire        d2   = (ay2 >= ax5);
    wire        same = (gx_r[11] == gy_r[11]);
    wire [1:0]  dir  = d0 ? 2'd0 : d2 ? 2'd2 : same ? 2'd1 : 2'd3;

    always @(posedge clk) begin
        if (!rst_n) begin
            v2 <= 1'b0;  u2 <= 1'b0;  l2 <= 1'b0;  gx_r <= 12'd0;  gy_r <= 12'd0;
            m_tvalid <= 1'b0;  m_tdata <= 16'd0;  m_tlast <= 1'b0;  m_tuser <= 1'b0;
        end else if (ce) begin
            gx_r <= gx;  gy_r <= gy;  v2 <= wv;  u2 <= wu;  l2 <= wl;
            m_tvalid <= v2;
            m_tdata  <= {6'b000000, dir, mag};
            m_tlast  <= l2;
            m_tuser  <= u2;
        end
    end

endmodule
