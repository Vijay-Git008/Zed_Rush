// canny_front_end_tb.v -- self-checking testbench for canny_front_end
// Input : f0_in.mem      Expected output: f0_edge.mem   (made by golden_all_in_one.py / golden_model.py)
// Pushes the frame through the DUT four times with different stall patterns and compares
// EVERY output pixel plus tlast / tuser. Also checks that the output is held stable while
// m_tvalid=1 and m_tready=0 (AXI4-Stream rule), that no extra pixels appear, and that the
// frame completes. Edit the paths below if your folder is different (use forward slashes).

`timescale 1ns / 1ps

module canny_front_end_tb;

    parameter W = 320;
    parameter H = 240;
    parameter N = W * H;
    parameter IN_FILE  = "C:/Naman/zedrush/expected/tb/f0_in.mem";
    parameter EXP_FILE = "C:/Naman/zedrush/expected/tb/f0_edge.mem";

    reg clk = 1'b0;
    always #5 clk = ~clk;                      // 100 MHz
    reg rst_n = 1'b0;

    reg  [8-1:0] s_tdata;
    reg        s_tvalid, s_tlast, s_tuser;
    wire       s_tready;
    wire [8-1:0] m_tdata;
    wire       m_tvalid, m_tlast, m_tuser;
    reg        m_tready;

    canny_front_end #(.W(W), .H(H)) dut (
        .clk(clk), .rst_n(rst_n),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready),
        .s_tlast(s_tlast), .s_tuser(s_tuser),
        .m_tdata(m_tdata), .m_tvalid(m_tvalid), .m_tready(m_tready),
        .m_tlast(m_tlast), .m_tuser(m_tuser)
    );

    reg [8-1:0] in_mem  [0:N-1];
    reg [8-1:0] exp_mem [0:N-1];

    integer send_idx, recv_idx, errors, pass, pass_start_errors, cycles;
    integer s_pct, r_pct, seed;
    reg     active;
    reg     prev_stall, prev_last, prev_user;
    reg [8-1:0] prev_data;

    task report_error;
        input [511:0] msg;
        begin
            errors = errors + 1;
            if (errors <= 10)
                $display("ERROR t=%0t pass %0d: %0s (pixel %0d: got %0h, expected %0h)",
                         $time, pass, msg, recv_idx, m_tdata, exp_mem[(recv_idx < N) ? recv_idx : 0]);
        end
    endtask

    // ---------------- driver + monitor (one clocked block) ----------------
    always @(posedge clk) begin : drv
        reg accepted;
        if (!rst_n) begin
            s_tvalid <= 1'b0; s_tdata <= 0; s_tlast <= 1'b0; s_tuser <= 1'b0;
            m_tready <= 1'b0; prev_stall <= 1'b0;
        end else begin
            // sink: random ready
            m_tready <= (({$random(seed)} % 100) < r_pct);

            // monitor: output must not change while stalled
            if (prev_stall && !(m_tvalid && m_tdata === prev_data &&
                                m_tlast === prev_last && m_tuser === prev_user))
                report_error("output changed or dropped while m_tready=0");
            prev_stall <= m_tvalid && !m_tready;
            prev_data  <= m_tdata;  prev_last <= m_tlast;  prev_user <= m_tuser;

            // monitor: check every transferred pixel
            if (m_tvalid && m_tready) begin
                if (recv_idx >= N) begin
                    report_error("extra output pixel");
                end else begin
                    if (m_tdata !== exp_mem[recv_idx]) report_error("pixel mismatch");
                    if (m_tlast !== ((recv_idx % W) == W-1)) report_error("tlast wrong");
                    if (m_tuser !== (recv_idx == 0)) report_error("tuser wrong");
                end
                recv_idx = recv_idx + 1;
            end

            // source: random valid, data held until accepted
            accepted = s_tvalid && s_tready;
            if (accepted) send_idx = send_idx + 1;
            if (!s_tvalid || accepted) begin
                if (active && send_idx < N && (({$random(seed)} % 100) < s_pct)) begin
                    s_tvalid <= 1'b1;
                    s_tdata  <= in_mem[send_idx];
                    s_tuser  <= (send_idx == 0);
                    s_tlast  <= ((send_idx % W) == W-1);
                end else begin
                    s_tvalid <= 1'b0;
                end
            end
        end
    end

    // ---------------- test sequence ----------------
    initial begin
`ifdef DUMP
        $dumpfile("canny_front_end_tb.vcd");
        $dumpvars(0, canny_front_end_tb);
`endif
        seed = 12345; errors = 0; active = 1'b0; send_idx = 0; recv_idx = 0;
        s_pct = 100; r_pct = 100; pass = 0;
        $readmemh(IN_FILE,  in_mem);
        $readmemh(EXP_FILE, exp_mem);
        if ((^in_mem[0] === 1'bx) || (^exp_mem[N-1] === 1'bx)) begin
            $display("ERROR: could not read %0s or %0s (check the paths at the top of the testbench)", IN_FILE, EXP_FILE);
            $finish;
        end

        repeat (5) @(posedge clk);
        #1 rst_n = 1'b1;
        repeat (3) @(posedge clk);

        for (pass = 0; pass < 4; pass = pass + 1) begin
            case (pass)
                0: begin s_pct = 100; r_pct = 100; end   // full speed, no stalls
                1: begin s_pct = 70;  r_pct = 70;  end   // random stalls on both sides
                2: begin s_pct = 100; r_pct = 25;  end   // slow receiver (heavy back-pressure)
                3: begin s_pct = 30;  r_pct = 100; end   // slow sender (gaps in the input)
            endcase
            #1;
            send_idx = 0; recv_idx = 0; pass_start_errors = errors; cycles = 0;
            active = 1'b1;
            while (recv_idx < N && cycles < N * 60) begin
                @(posedge clk);
                cycles = cycles + 1;
            end
            if (recv_idx < N) report_error("timeout: frame did not complete");
            #1 active = 1'b0;
            repeat (1200) @(posedge clk);               // drain: any extra output pixel is an error
            $display("pass %0d (send %0d%%, receive %0d%%): %0d pixels, %0d cycles, %0d errors",
                     pass, s_pct, r_pct, recv_idx, cycles, errors - pass_start_errors);
        end

        if (errors == 0) $display("*** canny_front_end: TEST PASSED, all 4 passes match the golden model ***");
        else             $display("*** canny_front_end: TEST FAILED, %0d errors ***", errors);
        $finish;
    end

endmodule
