module sram #(
    parameter int LANES  = 8,
    parameter int DATA_W = 8,
    parameter int DEPTH  = 16,               // Stores up to 4 tiles of 4x8 matrices
    parameter int ADDR_W = $clog2(DEPTH)
) (
    input  logic                    clk,

    // Write Port (Driven by Post-Processing Vector Unit)
    input  logic                    wr_en,
    input  logic [ADDR_W-1:0]       wr_addr,
    input  logic [LANES*DATA_W-1:0] wr_data,

    // Read Port (Driven by Host CPU / Next Layer DMA)
    input  logic                    rd_en,
    input  logic [ADDR_W-1:0]       rd_addr,
    output logic [LANES*DATA_W-1:0] rd_data
);

    // Memory Array (Infers BRAM / SRAM Macro)
    logic [LANES*DATA_W-1:0] mem [0:DEPTH-1];

    // Synchronous Write
    always_ff @(posedge clk) begin
        if (wr_en) begin
            mem[wr_addr] <= wr_data;
        end
    end

    // Synchronous Read (1-cycle read latency)
    always_ff @(posedge clk) begin
        if (rd_en) begin
            rd_data <= mem[rd_addr];
        end
    end

endmodule
