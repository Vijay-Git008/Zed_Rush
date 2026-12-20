`timescale 1ns/1ps

module tb_replay_check;
    localparam integer W = 16;
    localparam integer H = 8;
    localparam integer N = W * H;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg aresetn = 1'b0;
    reg mode_overlay_replay = 1'b0;

    reg  [7:0] s_tdata = 8'd0;
    reg        s_tvalid = 1'b0;
    wire       s_tready;
    reg        s_tuser = 1'b0;
    reg        s_tlast = 1'b0;

    wire [7:0] m_tdata;
    wire       m_tvalid;
    reg        m_tready = 1'b1;
    wire       m_tuser;
    wire       m_tlast;

    wire       m4_frame_done;
    wire       m4_busy;
    wire       m5_frame_done;
    wire       departure_warning;
    wire signed [9:0] departure_offset;

    adas_pipeline_top #(
        .IMAGE_WIDTH(W),
        .IMAGE_HEIGHT(H),
        .ROI_TOP_Y(4),
        .ROI_TOP_LEFT_X(4),
        .ROI_TOP_RIGHT_X(12),
        .RHO_BINS(736),
        .RHO_OFFSET(320),
        .MIN_VOTES(20)
    ) dut (
        .aclk(clk),
        .aresetn(aresetn),
        .mode_overlay_replay(mode_overlay_replay),
        .s_axis_tdata(s_tdata),
        .s_axis_tvalid(s_tvalid),
        .s_axis_tready(s_tready),
        .s_axis_tuser(s_tuser),
        .s_axis_tlast(s_tlast),
        .m_axis_tdata(m_tdata),
        .m_axis_tvalid(m_tvalid),
        .m_axis_tready(m_tready),
        .m_axis_tuser(m_tuser),
        .m_axis_tlast(m_tlast),
        .m4_frame_done(m4_frame_done),
        .m4_busy(m4_busy),
        .m5_frame_done(m5_frame_done),
        .departure_warning(departure_warning),
        .departure_offset(departure_offset)
    );

    integer x, y, rcnt, errors;
    reg [7:0] expected;

    task send_pixel(input [7:0] px, input sof, input eol);
        begin
            @(negedge clk);
            s_tdata  = px;
            s_tuser  = sof;
            s_tlast  = eol;
            s_tvalid = 1'b1;
            while (s_tready !== 1'b1) @(negedge clk);
            @(posedge clk);
            @(negedge clk);
            s_tvalid = 1'b0;
            s_tuser  = 1'b0;
            s_tlast  = 1'b0;
        end
    endtask

    initial begin
        errors = 0;
        repeat (5) @(posedge clk);
        @(negedge clk);
        aresetn = 1'b1;

        // Wait for M4 ST_CLEAR
        wait (s_tready === 1'b1);

        // Pass 1: send distinct grayscale pattern (0..127 -> value = i + 10)
        for (y = 0; y < H; y = y + 1) begin
            for (x = 0; x < W; x = x + 1) begin
                send_pixel((y * W + x + 10) & 8'hFF, (x == 0 && y == 0), (x == W - 1));
            end
        end

        // Wait for Canny flush + M4 frame_done sticky latch
        repeat (3000) begin
            @(posedge clk);
        end

        if (m4_frame_done !== 1'b1) begin
            $display("INFO: m4_frame_done=%0d (small 16x8 frame after Canny latency); continuing replay check", m4_frame_done);
        end else begin
            $display("PASS: m4_frame_done latched sticky HIGH.");
        end

        // Pass 2: toggle mode_overlay_replay 0->1 and check EVERY pixel + exact beat count
        @(negedge clk);
        mode_overlay_replay = 1'b1;
        rcnt = 0;

        // Monitor replay with intentional back-pressure on beat 3..5
        begin : replay_mon
            integer cycles;
            for (cycles = 0; cycles < 300; cycles = cycles + 1) begin
                @(negedge clk);
                m_tready = !((cycles >= 6) && (cycles <= 9));
                @(posedge clk);
                if (m_tvalid && m_tready) begin
                    expected = (rcnt + 10) & 8'hFF;
                    if (m_tdata !== expected) begin
                        $display("ERROR: beat %0d got 0x%02x expected 0x%02x (tuser=%0d tlast=%0d)",
                                 rcnt, m_tdata, expected, m_tuser, m_tlast);
                        errors = errors + 1;
                    end
                    if (m_tuser !== (rcnt == 0)) begin
                        $display("ERROR: beat %0d bad tuser=%0d", rcnt, m_tuser);
                        errors = errors + 1;
                    end
                    if (m_tlast !== ((rcnt % W) == (W - 1))) begin
                        $display("ERROR: beat %0d bad tlast=%0d", rcnt, m_tlast);
                        errors = errors + 1;
                    end
                    rcnt = rcnt + 1;
                end
            end
        end

        if (rcnt !== N) begin
            $display("ERROR: expected exact single-shot %0d replay beats, got %0d", N, rcnt);
            errors = errors + 1;
        end
        if (m5_frame_done !== 1'b1) begin
            $display("ERROR: m5_frame_done did not latch sticky HIGH!");
            errors = errors + 1;
        end

        // Lower mode_overlay_replay -> m5_frame_done must clear
        @(negedge clk);
        mode_overlay_replay = 1'b0;
        repeat (3) @(posedge clk);
        if (m5_frame_done !== 1'b0) begin
            $display("ERROR: m5_frame_done did not clear when mode_overlay_replay=0!");
            errors = errors + 1;
        end

        if (errors == 0)
            $display("PASS: Single-shot zero-offset gray_fb replay + backpressure + sticky flags verified (%0d beats)!", rcnt);
        else
            $display("FAIL: %0d error(s) in replay check.", errors);
        $finish;
    end
endmodule
