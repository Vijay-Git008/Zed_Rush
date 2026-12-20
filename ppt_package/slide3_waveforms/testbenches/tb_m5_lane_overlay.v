`timescale 1ns/1ps

module tb_m5_lane_overlay;
    localparam IMAGE_WIDTH  = 320;
    localparam IMAGE_HEIGHT = 240;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg resetn;
    reg lane_result_valid;
    reg left_valid;
    reg right_valid;
    reg [8:0] left_top_x;
    reg [8:0] left_bottom_x;
    reg [8:0] right_top_x;
    reg [8:0] right_bottom_x;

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

    wire departure_warning;
    wire signed [9:0] departure_offset;
    wire frame_done;

    integer x;
    integer y;
    integer monitor_x;
    integer monitor_y;
    integer error_count;
    reg saw_left_overlay;
    reg saw_right_overlay;
    reg saw_unchanged_pixel;

    m5_lane_overlay dut (
        .aclk                (clk),
        .aresetn             (resetn),
        .lane_result_valid   (lane_result_valid),
        .left_valid          (left_valid),
        .right_valid         (right_valid),
        .left_top_x          (left_top_x),
        .left_bottom_x       (left_bottom_x),
        .right_top_x         (right_top_x),
        .right_bottom_x      (right_bottom_x),
        .s_axis_tdata        (s_axis_tdata),
        .s_axis_tvalid       (s_axis_tvalid),
        .s_axis_tready       (s_axis_tready),
        .s_axis_tuser        (s_axis_tuser),
        .s_axis_tlast        (s_axis_tlast),
        .m_axis_tdata        (m_axis_tdata),
        .m_axis_tvalid       (m_axis_tvalid),
        .m_axis_tready       (m_axis_tready),
        .m_axis_tuser        (m_axis_tuser),
        .m_axis_tlast        (m_axis_tlast),
        .departure_warning   (departure_warning),
        .departure_offset   (departure_offset),
        .frame_done          (frame_done)
    );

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

    // Check the actual transferred pixels at three known locations.
    always @(posedge clk) begin
        if (resetn && m_axis_tvalid && m_axis_tready) begin
            if (m_axis_tuser) begin
                monitor_x = 0;
                monitor_y = 0;
            end

            if ((monitor_y == 180) && (monitor_x == 50)) begin
                if (m_axis_tdata == 8'hFF)
                    saw_left_overlay = 1'b1;
                else begin
                    $display("ERROR: left lane pixel was not overlaid.");
                    error_count = error_count + 1;
                end
            end

            if ((monitor_y == 180) && (monitor_x == 269)) begin
                if (m_axis_tdata == 8'hFF)
                    saw_right_overlay = 1'b1;
                else begin
                    $display("ERROR: right lane pixel was not overlaid.");
                    error_count = error_count + 1;
                end
            end

            if ((monitor_y == 180) && (monitor_x == 160)) begin
                if (m_axis_tdata == 8'h20)
                    saw_unchanged_pixel = 1'b1;
                else begin
                    $display("ERROR: non-lane pixel was unexpectedly changed.");
                    error_count = error_count + 1;
                end
            end

            if (m_axis_tlast) begin
                monitor_x = 0;
                monitor_y = monitor_y + 1;
            end else begin
                monitor_x = monitor_x + 1;
            end
        end
    end

    initial begin
        resetn = 1'b0;
        lane_result_valid = 1'b0;
        left_valid = 1'b1;
        right_valid = 1'b1;
        left_top_x = 9'd100;
        left_bottom_x = 9'd0;
        right_top_x = 9'd220;
        right_bottom_x = 9'd319;
        s_axis_tdata = 8'h20;
        s_axis_tvalid = 1'b0;
        s_axis_tuser = 1'b0;
        s_axis_tlast = 1'b0;
        m_axis_tready = 1'b1;
        monitor_x = 0;
        monitor_y = 0;
        error_count = 0;
        saw_left_overlay = 1'b0;
        saw_right_overlay = 1'b0;
        saw_unchanged_pixel = 1'b0;

        repeat (5) @(posedge clk);
        @(negedge clk);
        resetn = 1'b1;

        // Load the lane coordinates calculated by M4 before replaying the frame.
        @(negedge clk);
        lane_result_valid = 1'b1;
        @(negedge clk);
        lane_result_valid = 1'b0;

        $display("M5 TB: sending original grayscale frame for overlay...");
        for (y = 0; y < IMAGE_HEIGHT; y = y + 1) begin
            for (x = 0; x < IMAGE_WIDTH; x = x + 1) begin
                send_pixel(8'h20, ((x == 0) && (y == 0)), (x == IMAGE_WIDTH-1));
            end
        end

        wait (frame_done === 1'b1);
        @(negedge clk);

        if (!saw_left_overlay || !saw_right_overlay || !saw_unchanged_pixel) begin
            $display("ERROR: one or more M5 pixel checks were not observed.");
            error_count = error_count + 1;
        end

        if (departure_warning !== 1'b0) begin
            $display("ERROR: centered synthetic lane should not assert departure warning.");
            error_count = error_count + 1;
        end
        if (departure_offset !== -10'sd1) begin
            $display("ERROR: expected departure offset -1, got %0d.", departure_offset);
            error_count = error_count + 1;
        end

        if (error_count == 0)
            $display("PASS: M5 overlay and lane-departure test.");
        else
            $display("FAIL: M5 test reported %0d error(s).", error_count);

        #50;
        $finish;
    end

    initial begin
        #10000000;
        $display("TIMEOUT: M5 testbench did not finish.");
        $finish;
    end
endmodule
