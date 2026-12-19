`timescale 1ns / 1ps

// -----------------------------------------------------------------------------
// Self-checking testbench for M5 overlay_ldw.v
// Small frame parameters keep simulation quick while exercising the same logic.
// Checks:
//   1. Grayscale-to-RGB pass-through.
//   2. Left/right lane overlay colours.
//   3. LDW inactive when lane midpoint equals image centre.
//   4. LDW active when midpoint offset exceeds dep_thresh.
//   5. SOF/EOL sideband preservation and exact output pixel count.
//   6. Backpressure: output remains stable while m_tvalid && !m_tready.
//
// Stream convention: tuser = SOF; tlast = EOL (same as supplied M4 RTL).
// -----------------------------------------------------------------------------

module tb_overlay_ldw;
    localparam integer W = 32;
    localparam integer H = 24;
    localparam integer ROI_TOP = 8;

    reg clk;
    reg rst_n;

    reg [7:0] s_tdata;
    reg s_tvalid;
    reg s_tlast;
    reg s_tuser;
    wire s_tready;

    reg [8:0] l_xb;
    reg [8:0] l_xt;
    reg [8:0] r_xb;
    reg [8:0] r_xt;
    reg [1:0] lane_found;
    reg [8:0] dep_thresh;

    wire [23:0] m_tdata;
    wire m_tvalid;
    wire m_tlast;
    wire m_tuser;
    reg m_tready;
    wire ldw_warn;

    integer out_frame;
    integer out_x;
    integer out_y;
    integer output_count;
    integer negedge_count;
    integer timeout_count;
    integer errors;

    reg stalled_last_cycle;
    reg [25:0] stalled_bundle;

    overlay_ldw #(
        .FRAME_WIDTH(W),
        .FRAME_HEIGHT(H),
        .ROI_Y_TOP(ROI_TOP),
        .LINE_THICKNESS(0)
    ) dut (
        .clk(clk),
        .rst_n(rst_n),
        .s_tdata(s_tdata),
        .s_tvalid(s_tvalid),
        .s_tlast(s_tlast),
        .s_tuser(s_tuser),
        .s_tready(s_tready),
        .l_xb(l_xb),
        .l_xt(l_xt),
        .r_xb(r_xb),
        .r_xt(r_xt),
        .lane_found(lane_found),
        .dep_thresh(dep_thresh),
        .m_tdata(m_tdata),
        .m_tvalid(m_tvalid),
        .m_tlast(m_tlast),
        .m_tuser(m_tuser),
        .m_tready(m_tready),
        .ldw_warn(ldw_warn)
    );

    initial begin
        clk = 1'b0;
        forever #5 clk = ~clk;
    end

    // Deterministic backpressure pattern: periodically stop the output sink.
    // The source task honours s_tready, so no input item is dropped.
    always @(negedge clk) begin
        if (!rst_n) begin
            negedge_count = 0;
            m_tready = 1'b1;
        end else begin
            negedge_count = negedge_count + 1;
            m_tready = ((negedge_count % 7) != 2) &&
                       ((negedge_count % 7) != 3);
        end
    end

    // Scoreboard and output checks.
    always @(posedge clk) begin
        if (!rst_n) begin
            out_frame = -1;
            out_x = 0;
            out_y = 0;
            output_count = 0;
            errors = 0;
            stalled_last_cycle = 1'b0;
            stalled_bundle = 26'd0;
        end else begin
            // While stalled, all payload and sideband bits must remain stable.
            if (stalled_last_cycle) begin
                if ({m_tdata, m_tlast, m_tuser} !== stalled_bundle) begin
                    $display("FAIL: output changed while stalled at %0t", $time);
                    errors = errors + 1;
                end
            end
            stalled_last_cycle = m_tvalid && !m_tready;
            if (m_tvalid && !m_tready)
                stalled_bundle = {m_tdata, m_tlast, m_tuser};

            if (m_tvalid && m_tready) begin
                if (m_tuser) begin
                    out_frame = out_frame + 1;
                    out_x = 0;
                    out_y = 0;
                end

                // Background pixels must remain grayscale RGB888.
                if ((out_frame == 0) && (out_x == 0) && (out_y == 0)) begin
                    if (m_tdata !== 24'h404040) begin
                        $display("FAIL: grayscale pass-through frame 0 pixel (0,0): %h", m_tdata);
                        errors = errors + 1;
                    end
                end
                if ((out_frame == 1) && (out_x == 0) && (out_y == 0)) begin
                    if (m_tdata !== 24'h505050) begin
                        $display("FAIL: grayscale pass-through frame 1 pixel (0,0): %h", m_tdata);
                        errors = errors + 1;
                    end
                end

                // Frame 0: centred lane pair, expected normal overlay colours.
                if ((out_frame == 0) && (out_y == ROI_TOP) && (out_x == 10)) begin
                    if (m_tdata !== 24'h00FF00) begin
                        $display("FAIL: left lane colour expected green at frame0 (10,%0d), got %h", ROI_TOP, m_tdata);
                        errors = errors + 1;
                    end
                end
                if ((out_frame == 0) && (out_y == ROI_TOP) && (out_x == 20)) begin
                    if (m_tdata !== 24'h00FFFF) begin
                        $display("FAIL: right lane colour expected cyan at frame0 (20,%0d), got %h", ROI_TOP, m_tdata);
                        errors = errors + 1;
                    end
                end

                // Frame 1: shifted lane midpoint exceeds threshold, both lines red.
                if ((out_frame == 1) && (out_y == ROI_TOP) && (out_x == 14)) begin
                    if (m_tdata !== 24'hFF0000) begin
                        $display("FAIL: warning lane expected red at frame1 left line, got %h", m_tdata);
                        errors = errors + 1;
                    end
                end
                if ((out_frame == 1) && (out_y == ROI_TOP) && (out_x == 22)) begin
                    if (m_tdata !== 24'hFF0000) begin
                        $display("FAIL: warning lane expected red at frame1 right line, got %h", m_tdata);
                        errors = errors + 1;
                    end
                end

                if (m_tlast && (out_x != W-1)) begin
                    $display("FAIL: EOL asserted at x=%0d, expected %0d", out_x, W-1);
                    errors = errors + 1;
                end

                output_count = output_count + 1;

                if (m_tlast) begin
                    out_x = 0;
                    out_y = out_y + 1;
                end else begin
                    out_x = out_x + 1;
                end
            end
        end
    end

    // Source task: drive one pixel and hold it until a ready/valid transfer.
    task send_pixel;
        input [7:0] data;
        input       sof;
        input       eol;
        begin
            @(negedge clk);
            s_tdata  = data;
            s_tuser  = sof;
            s_tlast  = eol;
            s_tvalid = 1'b1;
            while (s_tready !== 1'b1)
                @(negedge clk);
            @(posedge clk);
            @(negedge clk);
            s_tvalid = 1'b0;
            s_tuser  = 1'b0;
            s_tlast  = 1'b0;
            s_tdata  = 8'h00;
        end
    endtask

    task send_frame;
        input [7:0] gray_value;
        integer x;
        integer y;
        begin
            for (y = 0; y < H; y = y + 1) begin
                for (x = 0; x < W; x = x + 1) begin
                    send_pixel(gray_value,
                               ((x == 0) && (y == 0)),
                               (x == W-1));
                end
            end
        end
    endtask

    initial begin
        rst_n = 1'b0;
        s_tdata = 8'h00;
        s_tvalid = 1'b0;
        s_tlast = 1'b0;
        s_tuser = 1'b0;
        m_tready = 1'b1;

        l_xb = 9'd4;
        l_xt = 9'd10;
        r_xb = 9'd28;
        r_xt = 9'd20;
        lane_found = 2'b11;
        dep_thresh = 9'd3;

        repeat (4) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;

        $display("M5 test 1: centred lanes; expect no LDW and green/cyan overlay.");
        send_frame(8'h40);
        // Allow the final output to drain.
        timeout_count = 0;
        while ((output_count < W*H) && (timeout_count < 10000)) begin
            @(negedge clk);
            timeout_count = timeout_count + 1;
        end
        if (timeout_count >= 10000) begin
            $display("FAIL: timeout draining frame 0");
            errors = errors + 1;
        end
        if (ldw_warn !== 1'b0) begin
            $display("FAIL: LDW should be inactive for centred lane midpoint");
            errors = errors + 1;
        end

        // New parameters are supplied before the next SOF. Bottom midpoint is
        // (10+30)/2=20, image centre is 16, so |offset|=4 > threshold 3.
        l_xb = 9'd10;
        l_xt = 9'd14;
        r_xb = 9'd30;
        r_xt = 9'd22;

        $display("M5 test 2: shifted lanes; expect LDW and red overlay.");
        send_frame(8'h50);

        timeout_count = 0;
        while ((output_count < 2*W*H) && (timeout_count < 10000)) begin
            @(negedge clk);
            timeout_count = timeout_count + 1;
        end
        if (timeout_count >= 10000) begin
            $display("FAIL: timeout draining frame 1");
            errors = errors + 1;
        end

        if (ldw_warn !== 1'b1) begin
            $display("FAIL: LDW should be active for shifted lane midpoint");
            errors = errors + 1;
        end

        if (output_count != 2*W*H) begin
            $display("FAIL: expected %0d output pixels, received %0d", 2*W*H, output_count);
            errors = errors + 1;
        end

        if (errors == 0)
            $display("PASS: M5 overlay, LDW, stream sidebands and backpressure checks passed.");
        else
            $display("FAIL: M5 testbench found %0d error(s).", errors);

        $finish;
    end

    // Global timeout protects against a stuck ready/valid handshake.
    initial begin
        #5000000;
        $display("FAIL: global simulation timeout");
        $finish;
    end

endmodule
