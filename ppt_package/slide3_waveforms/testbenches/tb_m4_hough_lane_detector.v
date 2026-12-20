`timescale 1ns/1ps

module tb_m4_hough_lane_detector;
    localparam IMAGE_WIDTH  = 320;
    localparam IMAGE_HEIGHT = 240;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg resetn;
    reg [7:0] s_axis_tdata;
    reg s_axis_tvalid;
    wire s_axis_tready;
    reg s_axis_tuser;
    reg s_axis_tlast;

    wire [7:0] m_axis_tdata;
    wire m_axis_tvalid;
    reg m_axis_tready;
    wire m_axis_tuser;
    wire m_axis_tlast;

    wire frame_done;
    wire busy;
    wire left_valid;
    wire right_valid;
    wire [8:0] left_top_x;
    wire [8:0] left_bottom_x;
    wire [8:0] right_top_x;
    wire [8:0] right_bottom_x;
    wire [5:0] left_theta_idx;
    wire [5:0] right_theta_idx;
    wire [9:0] left_rho_bin;
    wire [9:0] right_rho_bin;
    wire [9:0] left_peak_votes;
    wire [9:0] right_peak_votes;

    integer x;
    integer y;
    integer expected_left;
    integer expected_right;
    integer error_count;
    integer output_count;

    m4_hough_lane_detector dut (
        .aclk               (clk),
        .aresetn            (resetn),
        .s_axis_tdata       (s_axis_tdata),
        .s_axis_tvalid      (s_axis_tvalid),
        .s_axis_tready      (s_axis_tready),
        .s_axis_tuser       (s_axis_tuser),
        .s_axis_tlast       (s_axis_tlast),
        .m_axis_tdata       (m_axis_tdata),
        .m_axis_tvalid      (m_axis_tvalid),
        .m_axis_tready      (m_axis_tready),
        .m_axis_tuser       (m_axis_tuser),
        .m_axis_tlast       (m_axis_tlast),
        .frame_done         (frame_done),
        .busy               (busy),
        .left_valid         (left_valid),
        .right_valid        (right_valid),
        .left_top_x         (left_top_x),
        .left_bottom_x      (left_bottom_x),
        .right_top_x        (right_top_x),
        .right_bottom_x     (right_bottom_x),
        .left_theta_idx     (left_theta_idx),
        .right_theta_idx    (right_theta_idx),
        .left_rho_bin       (left_rho_bin),
        .right_rho_bin      (right_rho_bin),
        .left_peak_votes    (left_peak_votes),
        .right_peak_votes   (right_peak_votes)
    );

    function integer left_line_x;
        input integer row;
        begin
            left_line_x = 100 - (((row - 120) * 100) / 119);
        end
    endfunction

    function integer right_line_x;
        input integer row;
        begin
            right_line_x = 220 + (((row - 120) * 99) / 119);
        end
    endfunction

    task send_pixel;
        input [7:0] pixel;
        input       sof;
        input       eol;
        begin
            @(negedge clk);
            s_axis_tdata  = pixel;
            s_axis_tuser  = sof;
            s_axis_tlast  = eol;
            s_axis_tvalid = 1'b1;
            while (s_axis_tready !== 1'b1)
                @(negedge clk);
            @(posedge clk);
            @(negedge clk);
            s_axis_tvalid = 1'b0;
            s_axis_tuser  = 1'b0;
            s_axis_tlast  = 1'b0;
        end
    endtask

    function integer abs_int;
        input integer value;
        begin
            abs_int = (value < 0) ? -value : value;
        end
    endfunction

    always @(posedge clk) begin
        if (resetn && m_axis_tvalid && m_axis_tready) begin
            output_count = output_count + 1;
            if ((m_axis_tdata !== s_axis_tdata) ||
                (m_axis_tuser !== s_axis_tuser) ||
                (m_axis_tlast !== s_axis_tlast)) begin
                $display("ERROR: M4 pixel/sideband pass-through mismatch.");
                error_count = error_count + 1;
            end
        end
    end

    initial begin
        resetn       = 1'b0;
        s_axis_tdata = 8'd0;
        s_axis_tvalid = 1'b0;
        s_axis_tuser = 1'b0;
        s_axis_tlast = 1'b0;
        error_count = 0;
        output_count = 0;
        m_axis_tready = 1'b1;

        repeat (5) @(posedge clk);
        @(negedge clk);
        resetn = 1'b1;

        // Wait for the accumulator memories to complete their initial clear.
        wait (s_axis_tready === 1'b1);
        $display("M4 TB: sending a synthetic 320x240 edge frame...");

        for (y = 0; y < IMAGE_HEIGHT; y = y + 1) begin
            for (x = 0; x < IMAGE_WIDTH; x = x + 1) begin
                if ((y >= 120) &&
                    ((x == left_line_x(y)) || (x == right_line_x(y))))
                    send_pixel(8'hFF, ((x == 0) && (y == 0)), (x == IMAGE_WIDTH-1));
                else
                    send_pixel(8'h00, ((x == 0) && (y == 0)), (x == IMAGE_WIDTH-1));
            end
        end

        wait (frame_done === 1'b1);
        @(negedge clk);

        $display("M4 result: L valid=%0d theta=%0d rho=%0d votes=%0d endpoints=(%0d,%0d)",
                 left_valid, left_theta_idx, left_rho_bin, left_peak_votes,
                 left_top_x, left_bottom_x);
        $display("M4 result: R valid=%0d theta=%0d rho=%0d votes=%0d endpoints=(%0d,%0d)",
                 right_valid, right_theta_idx, right_rho_bin, right_peak_votes,
                 right_top_x, right_bottom_x);

        if (!left_valid || !right_valid) begin
            $display("ERROR: expected both synthetic lane lines to be detected.");
            error_count = error_count + 1;
        end else begin
            if (abs_int($signed({1'b0, left_top_x}) - 32'sd100) > 8) begin
                $display("ERROR: left top endpoint outside tolerance.");
                error_count = error_count + 1;
            end
            if (abs_int($signed({1'b0, left_bottom_x}) - 32'sd0) > 8) begin
                $display("ERROR: left bottom endpoint outside tolerance.");
                error_count = error_count + 1;
            end
            if (abs_int($signed({1'b0, right_top_x}) - 32'sd220) > 8) begin
                $display("ERROR: right top endpoint outside tolerance.");
                error_count = error_count + 1;
            end
            if (abs_int($signed({1'b0, right_bottom_x}) - 32'sd319) > 8) begin
                $display("ERROR: right bottom endpoint outside tolerance.");
                error_count = error_count + 1;
            end
            if ((left_peak_votes < 20) || (right_peak_votes < 20)) begin
                $display("ERROR: peak vote count below the configured threshold.");
                error_count = error_count + 1;
            end
        end

        if (output_count != (IMAGE_WIDTH * IMAGE_HEIGHT)) begin
            $display("ERROR: expected %0d pass-through pixels, got %0d.",
                     IMAGE_WIDTH * IMAGE_HEIGHT, output_count);
            error_count = error_count + 1;
        end

        if (error_count == 0)
            $display("PASS: M4 lane detection and pixel pass-through test.");
        else
            $display("FAIL: M4 test reported %0d error(s).", error_count);

        #50;
        $finish;
    end

    initial begin
        #10000000;
        $display("TIMEOUT: M4 testbench did not finish.");
        $finish;
    end
endmodule
