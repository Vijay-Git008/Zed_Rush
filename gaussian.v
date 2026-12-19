// gaussian3x3.v  -- Module 1 SKELETON (not yet verified)
// 3x3 Gaussian blur, kernel [1 2 1; 2 4 2; 1 2 1] / 16
// 8-bit grayscale in, 8-bit out, AXI4-Stream, one pixel per clock.
// Stall rule: the whole module advances only when (s_tvalid && m_tready).
// TODO list is at the bottom.

`timescale 1ns / 1ps

module gaussian3x3 #(
    parameter W = 320,          // pixels per line
    parameter H = 240           // lines per frame
)(
    input  wire        clk,
    input  wire        rst_n,   // synchronous, active low

    // AXI4-Stream slave (input pixels)
    input  wire [7:0]  s_tdata,
    input  wire        s_tvalid,
    output wire        s_tready,
    input  wire        s_tlast,     // last pixel of a line
    input  wire        s_tuser,     // first pixel of a frame

    // AXI4-Stream master (blurred pixels)
    output reg  [7:0]  m_tdata,
    output reg         m_tvalid,
    input  wire        m_tready,
    output reg         m_tlast,
    output reg         m_tuser
);

    // ---------------- handshake ----------------
    assign s_tready = m_tready;                 // no internal buffering
    wire advance = s_tvalid & m_tready;

    // ---------------- position counters ----------------
    reg [8:0] col;                              // 0..W-1
    reg [8:0] row;                              // 0..H-1 (only needs 8 bits, 9 for margin)

    always @(posedge clk) begin
        if (!rst_n) begin
            col <= 9'd0;
            row <= 9'd0;
        end else if (advance) begin
            if (s_tuser) begin                  // start of frame
                col <= 9'd1;
                row <= 9'd0;
            end else if (col == W-1) begin
                col <= 9'd0;
                row <= row + 9'd1;
            end else begin
                col <= col + 9'd1;
            end
        end
    end

    // ---------------- line buffers (2 lines) ----------------
    // TODO: switch to registered (synchronous) reads so Vivado infers BRAM.
    reg [7:0] lb1 [0:W-1];                      // previous line
    reg [7:0] lb2 [0:W-1];                      // line before that

    wire [8:0] wr_col = s_tuser ? 9'd0 : col;
    wire [7:0] mid = lb1[wr_col];
    wire [7:0] top = lb2[wr_col];
    wire [7:0] bot = s_tdata;

    always @(posedge clk) begin
        if (advance) begin
            lb1[wr_col] <= bot;
            lb2[wr_col] <= mid;
        end
    end

    // ---------------- 3x3 window (shift registers) ----------------
    reg [7:0] w00, w01, w02;
    reg [7:0] w10, w11, w12;
    reg [7:0] w20, w21, w22;

    always @(posedge clk) begin
        if (advance) begin
            w00 <= w01;  w01 <= w02;  w02 <= top;
            w10 <= w11;  w11 <= w12;  w12 <= mid;
            w20 <= w21;  w21 <= w22;  w22 <= bot;
        end
    end

    // ---------------- weighted sum (shifts and adds only) ----------------
    wire [11:0] sum =
          {4'd0, w00} + {3'd0, w01, 1'b0} + {4'd0, w02}
        + {3'd0, w10, 1'b0} + {2'd0, w11, 2'b00} + {3'd0, w12, 1'b0}
        + {4'd0, w20} + {3'd0, w21, 1'b0} + {4'd0, w22};

    wire [7:0] blurred = sum[11:4];             // divide by 16

    // ---------------- output register + valid ----------------
    // TODO: borders. For now the first 2 lines + 2 columns are marked invalid,
    // which makes the output smaller than the input. Decide: zero-pad or replicate
    // so the output stays 320x240, and make tlast/tuser line up exactly.
    wire window_ready = (row >= 9'd2) && (col >= 9'd2);

    always @(posedge clk) begin
        if (!rst_n) begin
            m_tvalid <= 1'b0;
            m_tdata  <= 8'd0;
            m_tlast  <= 1'b0;
            m_tuser  <= 1'b0;
        end else if (m_tready) begin
            m_tvalid <= advance & window_ready;
            m_tdata  <= blurred;
            m_tlast  <= 1'b0;                   // TODO: generate from col/row
            m_tuser  <= 1'b0;                   // TODO: generate from col/row
        end
    end

endmodule

// ---------------- TODO ----------------
// 1. Border handling (zero-pad or replicate) so output = 320x240.
// 2. Correct tlast / tuser on the output, delayed to match the window latency.
// 3. Registered BRAM reads for the line buffers.
// 4. Self-checking testbench vs. the Python golden model (compare every pixel).
// 5. Check for inferred latches and that no DSP48 is used (adds and shifts only).
