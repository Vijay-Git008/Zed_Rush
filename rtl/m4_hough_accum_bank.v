`timescale 1ns/1ps

// One rho-accumulator bank for one Hough theta angle.
// Split into a clean SDP BRAM block + 1-cycle forwarding RMW stage
// so Vivado infers Block RAM instead of LUTRAM across all 52 banks.
module m4_hough_accum_bank #(
    parameter ADDR_WIDTH  = 10,
    parameter DEPTH       = 736,
    parameter COUNT_WIDTH = 10
) (
    input  wire                  clk,
    input  wire                  resetn,

    input  wire                  clear_en,
    input  wire [ADDR_WIDTH-1:0] clear_addr,

    input  wire                  vote_en,
    input  wire [ADDR_WIDTH-1:0] vote_addr,

    input  wire                  scan_en,
    input  wire [ADDR_WIDTH-1:0] scan_addr,
    output wire [COUNT_WIDTH-1:0] scan_data
);

    localparam [COUNT_WIDTH-1:0] COUNT_MAX = {COUNT_WIDTH{1'b1}};

    (* ram_style = "block" *)
    reg [COUNT_WIDTH-1:0] mem [0:DEPTH-1];

    reg [COUNT_WIDTH-1:0] read_data_q;
    reg [ADDR_WIDTH-1:0]  read_addr_q;
    reg                   read_valid_q;

    // 1-cycle forwarding for consecutive votes hitting the same rho bin.
    reg [ADDR_WIDTH-1:0]  last_write_addr_q;
    reg [COUNT_WIDTH-1:0] last_write_data_q;
    reg                   last_write_valid_q;

    // Write-port mux (clear has priority over RMW vote write).
    wire                  ram_we;
    wire [ADDR_WIDTH-1:0] ram_write_addr;
    wire [COUNT_WIDTH-1:0] ram_write_data;

    // Read-port mux (scan takes priority over vote read).
    wire                  ram_re;
    wire [ADDR_WIDTH-1:0] ram_read_addr;

    wire [COUNT_WIDTH-1:0] base_count_w;
    wire [COUNT_WIDTH-1:0] next_count_w;

    assign scan_data      = read_data_q;
    assign ram_re         = vote_en | scan_en;
    assign ram_read_addr  = scan_en ? scan_addr : vote_addr;

    assign base_count_w   = (last_write_valid_q && (last_write_addr_q == read_addr_q))
                            ? last_write_data_q : read_data_q;
    assign next_count_w   = (base_count_w == COUNT_MAX)
                            ? COUNT_MAX : (base_count_w + {{(COUNT_WIDTH-1){1'b0}}, 1'b1});

    assign ram_we         = clear_en | read_valid_q;
    assign ram_write_addr = clear_en ? clear_addr : read_addr_q;
    assign ram_write_data = clear_en ? {COUNT_WIDTH{1'b0}} : next_count_w;

    // SDP BRAM inference block: no synchronous reset on mem or read_data_q.
    always @(posedge clk) begin
        if (ram_re) begin
            read_data_q <= mem[ram_read_addr];
        end
        if (ram_we) begin
            mem[ram_write_addr] <= ram_write_data;
        end
    end

    // Control & forwarding pipeline.
    always @(posedge clk) begin
        if (!resetn) begin
            read_addr_q        <= {ADDR_WIDTH{1'b0}};
            read_valid_q       <= 1'b0;
            last_write_addr_q  <= {ADDR_WIDTH{1'b0}};
            last_write_data_q  <= {COUNT_WIDTH{1'b0}};
            last_write_valid_q <= 1'b0;
        end else begin
            // Do not assert vote_valid while scanning so scan reads don't corrupt RMW.
            read_valid_q <= vote_en & ~scan_en;
            if (vote_en && !scan_en) begin
                read_addr_q <= vote_addr;
            end

            if (clear_en) begin
                last_write_valid_q <= 1'b0;
            end else if (read_valid_q) begin
                last_write_addr_q  <= read_addr_q;
                last_write_data_q  <= next_count_w;
                last_write_valid_q <= 1'b1;
            end else if (ram_re) begin
                last_write_valid_q <= 1'b0;
            end
        end
    end

endmodule
