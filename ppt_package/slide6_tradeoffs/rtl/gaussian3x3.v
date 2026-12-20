// gaussian3x3.v  -- Module 1: 3x3 Gaussian blur, kernel [1 2 1; 2 4 2; 1 2 1] / 16
//
// Matches golden_model.py bit for bit:
//   * 8-bit grayscale in, 8-bit out, 320x240, one pixel per clock
//   * borders: edge pixels are REPLICATED (output stays 320x240)
//   * out = (weighted sum) >> 4        (shifts and adds only, 0 DSP48)
//
// AXI4-Stream:
//   * s_tready is low only while the module flushes the last line of a frame
//     (W+1 cycles per frame) or while the output is stalled by m_tready.
//   * The module assumes complete frames of exactly W x H pixels. It counts rows
//     and columns itself, so s_tlast / s_tuser are accepted but not used.
//   * Output m_tuser marks the first pixel of the frame, m_tlast the last pixel of each line.
//   * Output data/valid/last/user are held stable while m_tvalid=1 and m_tready=0.
//
// Latency: W+2 clocks from the first input pixel to the first output pixel.
// Line buffer: one 16-bit x W memory (holds the previous two lines) -> 1 BRAM18.

`timescale 1ns / 1ps

module gaussian3x3 #(
    parameter W = 320,          // pixels per line
    parameter H = 240           // lines per frame
)(
    // Optional (uncomment when connecting the AXI DMA, removes clock/reset warnings):
    // (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk CLK" *)
    // (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s:m, ASSOCIATED_RESET rst_n" *)
    input  wire        clk,
    // (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 rst_n RST" *)
    // (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input  wire        rst_n,   // synchronous, active low

    // AXI4-Stream slave (input pixels)
    input  wire [7:0]  s_tdata,
    input  wire        s_tvalid,
    output wire        s_tready,
    input  wire        s_tlast,     // not used (module counts pixels itself)
    input  wire        s_tuser,     // not used (module counts pixels itself)

    // AXI4-Stream master (blurred pixels)
    output reg  [7:0]  m_tdata,
    output reg         m_tvalid,
    input  wire        m_tready,
    output reg         m_tlast,
    output reg         m_tuser
);

    // ------------------------------------------------------------------
    // Flow control. The whole pipeline moves only when the output register
    // is free or being read (ce). A "push" is one step of the pipeline:
    // a real input pixel, or a dummy pixel while flushing the last line.
    // ------------------------------------------------------------------
    reg        flush;                         // 1 = flushing last line (W+1 dummy pushes)
    reg  [8:0] col, row;                      // position of the pixel being pushed
    reg  [8:0] ocol, orow;                    // position of the OUTPUT pixel being produced

    wire ce         = ~m_tvalid | m_tready;
    assign s_tready = ce & ~flush;
    wire push       = flush ? ce : (s_tvalid & ce);

    wire col_wrap   = (col == W-1);
    wire last_flush = flush & (row == H+1);   // final dummy push of the frame
    wire [8:0] col_next = ~push      ? col :
                          last_flush ? 9'd0 :
                          col_wrap   ? 9'd0 : col + 9'd1;

    // the first W+1 pushes only fill the buffers; output starts at push number W+1
    wire valid_push = push & ((row >= 2) | ((row == 1) & (col >= 1)));

    // ------------------------------------------------------------------
    // Line buffer: BRAM, synchronous read. Word = {line r-2, line r-1}.
    // The read address is the NEXT column, so the data is ready on the next push.
    // ------------------------------------------------------------------
    (* ram_style = "block" *) reg [15:0] lb [0:W-1];
    integer k;
    initial for (k = 0; k < W; k = k + 1) lb[k] = 16'd0;

    reg  [15:0] rd;
    wire [7:0]  din    = flush ? 8'd0 : s_tdata;
    wire [7:0]  rd_mid = rd[7:0];             // pixel of line r-1, same column
    wire [7:0]  rd_top = rd[15:8];            // pixel of line r-2, same column

    always @(posedge clk) begin
        if (push) lb[col] <= {rd_mid, din};
        rd <= lb[col_next];
    end

    // ------------------------------------------------------------------
    // Position counters and flush state machine (synchronous reset)
    // ------------------------------------------------------------------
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
                if (~flush & (row == H-1) & col_wrap) flush <= 1'b1;   // last real pixel accepted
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

    // ------------------------------------------------------------------
    // 3x3 window (shift registers). a = top row, b = middle row, c = bottom row.
    // Column 0 = left, 1 = centre, 2 = right.
    // ------------------------------------------------------------------
    reg [7:0] a0, a1, a2, b0, b1, b2, c0, c1, c2;
    always @(posedge clk) begin
        if (push) begin
            a0 <= a1;  a1 <= a2;  a2 <= rd_top;
            b0 <= b1;  b1 <= b2;  b2 <= rd_mid;
            c0 <= c1;  c1 <= c2;  c2 <= din;
        end
    end

    // flags that travel with the window to the output stage
    reg v1, v1_user, v1_last, v1_L, v1_R, v1_T, v1_B;

    // ------------------------------------------------------------------
    // Border replication + weighted sum (combinational, shifts and adds only)
    // ------------------------------------------------------------------
    wire [7:0] t0 = v1_T ? b0 : a0;           // top row missing  -> copy middle row
    wire [7:0] t1 = v1_T ? b1 : a1;
    wire [7:0] t2 = v1_T ? b2 : a2;
    wire [7:0] u0 = v1_B ? b0 : c0;           // bottom row missing -> copy middle row
    wire [7:0] u1 = v1_B ? b1 : c1;
    wire [7:0] u2 = v1_B ? b2 : c2;

    wire [9:0] s0 = {2'b00, t0} + {1'b0, b0, 1'b0} + {2'b00, u0};   // column sums (1 2 1)
    wire [9:0] s1 = {2'b00, t1} + {1'b0, b1, 1'b0} + {2'b00, u1};
    wire [9:0] s2 = {2'b00, t2} + {1'b0, b2, 1'b0} + {2'b00, u2};

    wire [9:0] sl = v1_L ? s1 : s0;           // left column missing  -> copy centre column
    wire [9:0] sr = v1_R ? s1 : s2;           // right column missing -> copy centre column

    wire [11:0] total = {2'b00, sl} + {1'b0, s1, 1'b0} + {2'b00, sr};
    wire [7:0]  blur  = total[11:4];          // divide by 16

    // ------------------------------------------------------------------
    // Output register stage (holds data while m_tvalid=1 and m_tready=0)
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rst_n) begin
            v1 <= 1'b0;  v1_user <= 1'b0;  v1_last <= 1'b0;
            v1_L <= 1'b0; v1_R <= 1'b0; v1_T <= 1'b0; v1_B <= 1'b0;
            m_tvalid <= 1'b0;  m_tdata <= 8'd0;  m_tlast <= 1'b0;  m_tuser <= 1'b0;
        end else if (ce) begin
            m_tvalid <= v1;
            m_tdata  <= blur;
            m_tlast  <= v1_last;
            m_tuser  <= v1_user;
            v1       <= valid_push;
            if (valid_push) begin
                v1_user <= (ocol == 0) & (orow == 0);
                v1_last <= (ocol == W-1);
                v1_L    <= (ocol == 0);
                v1_R    <= (ocol == W-1);
                v1_T    <= (orow == 0);
                v1_B    <= (orow == H-1);
            end
        end
    end

endmodule
