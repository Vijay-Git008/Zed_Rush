module canny3x3 #(
    parameter W = 320,
    parameter H = 240,
    parameter LOW_THRESHOLD = 40,
    parameter HIGH_THRESHOLD = 100
)(
    input clk,
    input rst_n,

    input [7:0] s_mag,
    input [1:0] s_dir,
    input s_tvalid,
    output s_tready,
    input s_tlast,
    input s_tuser,

    output reg [7:0] m_tdata,
    output reg m_tvalid,
    input m_tready,
    output reg m_tlast,
    output reg m_tuser
);

    // Two line buffers for storing previous image rows
    reg [7:0] line1 [0:W-1];
    reg [7:0] line2 [0:W-1];

    reg [1:0] dir_line1 [0:W-1];
    reg [1:0] dir_line2 [0:W-1];

    // Pixel coordinates
    reg [8:0] col;
    reg [8:0] row;

    // 3x3 magnitude window registers
    reg [7:0] t0, t1;
    reg [7:0] m0, m1;
    reg [7:0] b0, b1;

    // 3x3 direction window registers
    reg [1:0] dt0, dt1;
    reg [1:0] dm0, dm1;
    reg [1:0] db0, db1;

    wire advance;
    assign s_tready = m_tready;
    assign advance = s_tvalid && s_tready;

    // Current column pixels
    wire [7:0] top = line2[col];
    wire [7:0] mid = line1[col];
    wire [7:0] bot = s_mag;

    wire [1:0] dtop = dir_line2[col];
    wire [1:0] dmid = dir_line1[col];
    wire [1:0] dbot = s_dir;

    // NMS signals
    reg [7:0] centre;
    reg [7:0] neighbour1;
    reg [7:0] neighbour2;

    reg keep_pixel;
    reg strong_neighbour;

    // Non-maximum suppression
    always @(*) begin

        centre = m1;
        neighbour1 = 0;
        neighbour2 = 0;

        case (dm1)

            // Horizontal gradient direction
            2'b00: begin
                neighbour1 = m0;
                neighbour2 = mid;
            end

            // Diagonal direction
            2'b01: begin
                neighbour1 = t0;
                neighbour2 = bot;
            end

            // Vertical gradient direction
            2'b10: begin
                neighbour1 = t1;
                neighbour2 = b1;
            end

            // Other diagonal direction
            2'b11: begin
                neighbour1 = top;
                neighbour2 = b0;
            end

        endcase

        keep_pixel =
            (centre >= neighbour1) &&
            (centre >= neighbour2);

        // Check whether any surrounding pixel is strong
        strong_neighbour =
            (t0 >= HIGH_THRESHOLD) ||
            (t1 >= HIGH_THRESHOLD) ||
            (top >= HIGH_THRESHOLD) ||
            (m0 >= HIGH_THRESHOLD) ||
            (mid >= HIGH_THRESHOLD) ||
            (b0 >= HIGH_THRESHOLD) ||
            (b1 >= HIGH_THRESHOLD) ||
            (bot >= HIGH_THRESHOLD);

    end

    // Main sequential processing
    always @(posedge clk) begin

        if (!rst_n) begin

            col <= 0;
            row <= 0;

            t0 <= 0;
            t1 <= 0;
            m0 <= 0;
            m1 <= 0;
            b0 <= 0;
            b1 <= 0;

            dt0 <= 0;
            dt1 <= 0;
            dm0 <= 0;
            dm1 <= 0;
            db0 <= 0;
            db1 <= 0;

            m_tdata <= 0;
            m_tvalid <= 0;
            m_tlast <= 0;
            m_tuser <= 0;

        end

        else begin

            // Clear valid after output is accepted
            if (m_tvalid && m_tready)
                m_tvalid <= 0;

            if (advance) begin

                // Start of a new frame
                if (s_tuser) begin

                    col <= 1;
                    row <= 0;

                    t0 <= 0;
                    t1 <= 0;
                    m0 <= 0;
                    m1 <= 0;
                    b0 <= 0;
                    b1 <= 0;

                    dt0 <= 0;
                    dt1 <= 0;
                    dm0 <= 0;
                    dm1 <= 0;
                    db0 <= 0;
                    db1 <= 0;

                    line1[0] <= s_mag;
                    line2[0] <= 0;

                    dir_line1[0] <= s_dir;
                    dir_line2[0] <= 0;

                end

                else begin

                    // Update line buffers
                    line2[col] <= mid;
                    line1[col] <= bot;

                    dir_line2[col] <= dmid;
                    dir_line1[col] <= dbot;

                    // Update magnitude window
                    t0 <= t1;
                    t1 <= top;

                    m0 <= m1;
                    m1 <= mid;

                    b0 <= b1;
                    b1 <= bot;

                    // Update direction window
                    dt0 <= dt1;
                    dt1 <= dtop;

                    dm0 <= dm1;
                    dm1 <= dmid;

                    db0 <= db1;
                    db1 <= dbot;

                    // Process only when 3x3 window is available
                    if ((row >= 2) && (col >= 2)) begin

                        // Strong edge
                        if (keep_pixel &&
                            (centre >= HIGH_THRESHOLD)) begin

                            m_tdata <= 8'd255;

                        end

                        // Weak edge connected to a strong neighbour
                        else if (keep_pixel &&
                                 (centre >= LOW_THRESHOLD) &&
                                 strong_neighbour) begin

                            m_tdata <= 8'd255;

                        end

                        // Not an edge
                        else begin

                            m_tdata <= 8'd0;

                        end

                        m_tvalid <= 1;
                        m_tlast <= (col == W-1);
                        m_tuser <= (row == 2 && col == 2);

                    end

                    // Update coordinates
                    if (col == W-1) begin

                        col <= 0;

                        if (row < H-1)
                            row <= row + 1'b1;

                    end

                    else begin

                        col <= col + 1'b1;

                    end

                end
            end
        end
    end

endmodule
