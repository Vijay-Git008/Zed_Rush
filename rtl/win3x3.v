// win3x3.v -- shared 3x3 sliding-window engine used by Sobel, NMS and Hysteresis.
//
// One pixel per clock in, one resolved 3x3 window per clock out (after W+1 clocks of fill).
//   DW   : bits per pixel
//   REPL : 1 = replicate the edge pixels at the image border (used by Sobel, like pad 'edge')
//          0 = zero outside the image                       (used by NMS and hysteresis)
//
// The parent module owns the output register and passes in 'ce' (pipeline enable =
// output slot free). Everything here moves only when ce=1, so back-pressure works.
// Frames must be exactly W x H pixels. s_tready goes low for W+1 clocks at the end of
// each frame while the last line is flushed through the window.

`timescale 1ns / 1ps

module win3x3 #(
    parameter W    = 320,
    parameter H    = 240,
    parameter DW   = 8,
    parameter REPL = 1
)(
    input  wire          clk,
    input  wire          rst_n,           // synchronous, active low

    input  wire [DW-1:0] s_tdata,
    input  wire          s_tvalid,
    output wire          s_tready,
    input  wire          ce,              // pipeline enable from the parent

    output reg           win_valid,       // the window below is a real output position
    output reg           win_user,        // first pixel of the frame
    output reg           win_last,        // last pixel of a line
    output wire [DW-1:0] p00, p01, p02,   // top row    (left, centre, right)
    output wire [DW-1:0] p10, p11, p12,   // middle row
    output wire [DW-1:0] p20, p21, p22    // bottom row
);

    reg        flush;
    reg  [8:0] col, row;                  // position of the pixel being pushed
    reg  [8:0] ocol, orow;                // position of the window centre being produced

    assign s_tready = ce & ~flush;
    wire push       = flush ? ce : (s_tvalid & ce);
    wire col_wrap   = (col == W-1);
    wire last_flush = flush & (row == H+1);
    wire [8:0] col_next = ~push      ? col :
                          last_flush ? 9'd0 :
                          col_wrap   ? 9'd0 : col + 9'd1;
    wire valid_push = push & ((row >= 2) | ((row == 1) & (col >= 1)));

    // ---- line buffer (BRAM, synchronous read, read address = next column) ----
    (* ram_style = "block" *) reg [2*DW-1:0] lb [0:W-1];
    integer k;
    initial for (k = 0; k < W; k = k + 1) lb[k] = {(2*DW){1'b0}};

    reg  [2*DW-1:0] rd;
    wire [DW-1:0]   din    = flush ? {DW{1'b0}} : s_tdata;
    wire [DW-1:0]   rd_mid = rd[DW-1:0];
    wire [DW-1:0]   rd_top = rd[2*DW-1:DW];

    always @(posedge clk) begin
        if (push) lb[col] <= {rd_mid, din};
        rd <= lb[col_next];
    end

    // ---- counters + flush state (synchronous reset) ----
    always @(posedge clk) begin
        if (!rst_n) begin
            col <= 9'd0;  row <= 9'd0;  flush <= 1'b0;
            ocol <= 9'd0; orow <= 9'd0;
        end else if (push) begin
            if (last_flush) begin
                col <= 9'd0;  row <= 9'd0;  flush <= 1'b0;
            end else begin
                col <= col_wrap ? 9'd0 : col + 9'd1;
                if (col_wrap) row <= row + 9'd1;
                if (~flush & (row == H-1) & col_wrap) flush <= 1'b1;
            end
            if (valid_push) begin
                if (ocol == W-1) begin
                    ocol <= 9'd0;
                    orow <= (orow == H-1) ? 9'd0 : orow + 9'd1;
                end else begin
                    ocol <= ocol + 9'd1;
                end
            end
        end
    end

    // ---- 3x3 window shift registers ----
    reg [DW-1:0] a0, a1, a2, b0, b1, b2, c0, c1, c2;
    always @(posedge clk) begin
        if (push) begin
            a0 <= a1;  a1 <= a2;  a2 <= rd_top;
            b0 <= b1;  b1 <= b2;  b2 <= rd_mid;
            c0 <= c1;  c1 <= c2;  c2 <= din;
        end
    end

    // ---- flags that travel with the window ----
    reg v_L, v_R, v_T, v_B;
    always @(posedge clk) begin
        if (!rst_n) begin
            win_valid <= 1'b0; win_user <= 1'b0; win_last <= 1'b0;
            v_L <= 1'b0; v_R <= 1'b0; v_T <= 1'b0; v_B <= 1'b0;
        end else if (ce) begin
            win_valid <= valid_push;
            if (valid_push) begin
                win_user <= (ocol == 0) & (orow == 0);
                win_last <= (ocol == W-1);
                v_L <= (ocol == 0);
                v_R <= (ocol == W-1);
                v_T <= (orow == 0);
                v_B <= (orow == H-1);
            end
        end
    end

    // ---- border handling: replicate (REPL=1) or zero (REPL=0) ----
    wire [DW-1:0] zero = {DW{1'b0}};
    wire [DW-1:0] t0 = v_T ? (REPL ? b0 : zero) : a0;     // vertical first ...
    wire [DW-1:0] t1 = v_T ? (REPL ? b1 : zero) : a1;
    wire [DW-1:0] t2 = v_T ? (REPL ? b2 : zero) : a2;
    wire [DW-1:0] u0 = v_B ? (REPL ? b0 : zero) : c0;
    wire [DW-1:0] u1 = v_B ? (REPL ? b1 : zero) : c1;
    wire [DW-1:0] u2 = v_B ? (REPL ? b2 : zero) : c2;

    assign p00 = v_L ? (REPL ? t1 : zero) : t0;           // ... then horizontal
    assign p01 = t1;
    assign p02 = v_R ? (REPL ? t1 : zero) : t2;
    assign p10 = v_L ? (REPL ? b1 : zero) : b0;
    assign p11 = b1;
    assign p12 = v_R ? (REPL ? b1 : zero) : b2;
    assign p20 = v_L ? (REPL ? u1 : zero) : u0;
    assign p21 = u1;
    assign p22 = v_R ? (REPL ? u1 : zero) : u2;

endmodule
