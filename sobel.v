module sobel3x3 #(
    parameter W = 320,
    parameter H = 240
)(
    input clk,
    input rst_n,

    input [7:0] s_tdata,
    input s_tvalid,
    output s_tready,
    input s_tlast,
    input s_tuser,

    output reg [7:0] m_mag,
    output reg [1:0] m_dir,
    output reg m_tvalid,
    input m_tready,
    output reg m_tlast,
    output reg m_tuser
);

    reg [7:0] line1 [0:W-1];
    reg [7:0] line2 [0:W-1];

    reg [8:0] col;
    reg [8:0] row;

    reg [7:0] t0, t1;
    reg [7:0] m0, m1;
    reg [7:0] b0, b1;

    wire advance = s_tvalid && s_tready;
    assign s_tready = m_tready;

    wire [7:0] top = line2[col];
    wire [7:0] mid = line1[col];
    wire [7:0] bot = s_tdata;

    integer gx;
    integer gy;
    integer abs_gx;
    integer abs_gy;
    integer mag_value;

    always @(posedge clk) begin
        if (!rst_n) begin
            col       <= 0;
            row       <= 0;
            t0        <= 0;
            t1        <= 0;
            m0        <= 0;
            m1        <= 0;
            b0        <= 0;
            b1        <= 0;
            m_mag     <= 0;
            m_dir     <= 0;
            m_tvalid  <= 0;
            m_tlast   <= 0;
            m_tuser   <= 0;
        end
        else begin

            if (m_tvalid && m_tready)
                m_tvalid <= 0;

            if (advance) begin

                if (s_tuser) begin
                    col <= 1;
                    row <= 0;

                    t0 <= 0;
                    t1 <= 0;
                    m0 <= 0;
                    m1 <= 0;
                    b0 <= 0;
                    b1 <= 0;

                    line1[0] <= s_tdata;
                    line2[0] <= 0;
                end
                else begin

                    line2[col] <= mid;
                    line1[col] <= bot;

                    t0 <= t1;
                    t1 <= top;

                    m0 <= m1;
                    m1 <= mid;

                    b0 <= b1;
                    b1 <= bot;

                    if ((row >= 2) && (col >= 2)) begin

                        gx = -t0 + 2*t1 + top
                             - b0 + 2*b1 + bot;

                        gy = -t0 - 2*t1 - top
                             + b0 + 2*b1 + bot;

                        abs_gx = (gx < 0) ? -gx : gx;
                        abs_gy = (gy < 0) ? -gy : gy;

                        mag_value = abs_gx + abs_gy;

                        if (mag_value > 255)
                            m_mag <= 8'd255;
                        else
                            m_mag <= mag_value[7:0];

                        if (abs_gx > (2 * abs_gy))
                            m_dir <= 2'b00;
                        else if (abs_gy > (2 * abs_gx))
                            m_dir <= 2'b10;
                        else if ((gx < 0) == (gy < 0))
                            m_dir <= 2'b01;
                        else
                            m_dir <= 2'b11;

                        m_tvalid <= 1;
                        m_tlast  <= (col == W-1);
                        m_tuser  <= (row == 2 && col == 2);
                    end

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
