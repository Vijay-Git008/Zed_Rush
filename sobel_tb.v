`timescale 1ns/1ps

module tb_sobel3x3;

    reg clk;
    reg rst_n;

    reg [7:0] s_tdata;
    reg s_tvalid;
    wire s_tready;
    reg s_tlast;
    reg s_tuser;

    wire [7:0] m_mag;
    wire [1:0] m_dir;
    wire m_tvalid;
    reg m_tready;
    wire m_tlast;
    wire m_tuser;

    integer x, y;
    integer output_count;
    integer edge_count;

    sobel3x3 #(
        .W(5),
        .H(5)
    ) dut (
        .clk(clk),
        .rst_n(rst_n),
        .s_tdata(s_tdata),
        .s_tvalid(s_tvalid),
        .s_tready(s_tready),
        .s_tlast(s_tlast),
        .s_tuser(s_tuser),
        .m_mag(m_mag),
        .m_dir(m_dir),
        .m_tvalid(m_tvalid),
        .m_tready(m_tready),
        .m_tlast(m_tlast),
        .m_tuser(m_tuser)
    );

    always #5 clk = ~clk;

    always @(posedge clk) begin
        if (rst_n && m_tvalid && m_tready) begin
            output_count = output_count + 1;

            if (m_mag != 0)
                edge_count = edge_count + 1;

            $display("Sobel output: magnitude=%d direction=%b",
                     m_mag, m_dir);
        end
    end

    initial begin
        clk = 0;
        rst_n = 0;

        s_tdata = 0;
        s_tvalid = 0;
        s_tlast = 0;
        s_tuser = 0;
        m_tready = 1;

        output_count = 0;
        edge_count = 0;

        #20;
        rst_n = 1;

        for (y = 0; y < 5; y = y + 1) begin
            for (x = 0; x < 5; x = x + 1) begin

                @(negedge clk);

                s_tvalid = 1;
                s_tuser = (x == 0 && y == 0);
                s_tlast = (x == 4);

                if (x < 2)
                    s_tdata = 0;
                else
                    s_tdata = 255;

                @(posedge clk);
            end
        end

        @(negedge clk);
        s_tvalid = 0;
        s_tuser = 0;
        s_tlast = 0;

        repeat (5) @(posedge clk);

        $display("--------------------------------");
        $display("Sobel output count = %0d", output_count);
        $display("Non-zero edge count = %0d", edge_count);
        $display("--------------------------------");

        if (output_count == 9 && edge_count > 0)
            $display("SOBEL TEST PASSED");
        else
            $display("SOBEL TEST FAILED");

        $finish;
    end

endmodule
