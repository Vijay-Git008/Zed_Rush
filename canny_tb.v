`timescale 1ns/1ps

module tb_canny3x3;

    reg clk;
    reg rst_n;

    reg [7:0] s_mag;
    reg [1:0] s_dir;
    reg s_tvalid;
    wire s_tready;
    reg s_tlast;
    reg s_tuser;

    wire [7:0] m_tdata;
    wire m_tvalid;
    reg m_tready;
    wire m_tlast;
    wire m_tuser;

    integer x, y;
    integer output_count;
    integer edge_count;

    // Instantiate Canny module
    canny3x3 #(
        .W(5),
        .H(5),
        .LOW_THRESHOLD(40),
        .HIGH_THRESHOLD(100)
    ) dut (
        .clk(clk),
        .rst_n(rst_n),

        .s_mag(s_mag),
        .s_dir(s_dir),
        .s_tvalid(s_tvalid),
        .s_tready(s_tready),
        .s_tlast(s_tlast),
        .s_tuser(s_tuser),

        .m_tdata(m_tdata),
        .m_tvalid(m_tvalid),
        .m_tready(m_tready),
        .m_tlast(m_tlast),
        .m_tuser(m_tuser)
    );

    // Clock generation: 10 ns period
    always #5 clk = ~clk;

    // Count output pixels
    always @(posedge clk) begin
        if (rst_n && m_tvalid && m_tready) begin

            output_count = output_count + 1;

            if (m_tdata == 8'd255)
                edge_count = edge_count + 1;

            $display("Time=%0t | Canny Output=%0d",
                     $time, m_tdata);
        end
    end

    initial begin

        clk = 0;
        rst_n = 0;

        s_mag = 0;
        s_dir = 0;
        s_tvalid = 0;
        s_tlast = 0;
        s_tuser = 0;

        m_tready = 1;

        output_count = 0;
        edge_count = 0;

        // Reset
        #20;
        rst_n = 1;

        // Generate 5x5 input magnitude image
        for (y = 0; y < 5; y = y + 1) begin

            for (x = 0; x < 5; x = x + 1) begin

                @(negedge clk);

                s_tvalid = 1;

                // First pixel of frame
                s_tuser = (x == 0 && y == 0);

                // Last pixel of each row
                s_tlast = (x == 4);

                // Create a vertical strong edge
                if (x == 2)
                    s_mag = 8'd200;
                else if (x == 1 || x == 3)
                    s_mag = 8'd30;
                else
                    s_mag = 8'd0;

                // Horizontal gradient direction
                s_dir = 2'b00;

                @(posedge clk);

            end
        end

        // Stop input
        @(negedge clk);

        s_tvalid = 0;
        s_tuser = 0;
        s_tlast = 0;

        // Wait for remaining outputs
        repeat (5) @(posedge clk);

        // Display results
        $display("--------------------------------");
        $display("Total output pixels = %0d", output_count);
        $display("Detected edge pixels = %0d", edge_count);
        $display("--------------------------------");

        if (output_count == 9 && edge_count > 0)
            $display("CANNY TEST PASSED");
        else
            $display("CANNY TEST FAILED");

        $finish;

    end

endmodule
