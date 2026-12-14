module tiny_npu_frontend_srams #(
    parameter int R           = 4,
    parameter int C           = 8,
    parameter int DATA_W      = 8,
    parameter int ACC_W       = 32,
    parameter int A_DEPTH     = 1024,
    parameter int B_DEPTH     = 1024,
    parameter int BIAS_DEPTH  = 256,
    parameter int A_ADDR_W    = $clog2(A_DEPTH),
    parameter int B_ADDR_W    = $clog2(B_DEPTH),
    parameter int BIAS_ADDR_W = $clog2(BIAS_DEPTH)
)(
    input  logic                         clk,

    // -----------------------------------------------------
    // Host / DMA Write Interfaces
    // -----------------------------------------------------
    // Input SRAM (A): 4 x 8-bit = 32-bit word
    input  logic                         a_wr_en,
    input  logic [A_ADDR_W-1:0]          a_wr_addr,
    input  logic [R*DATA_W-1:0]          a_wr_data,

    // Weight SRAM (B): 8 x 8-bit = 64-bit word
    input  logic                         b_wr_en,
    input  logic [B_ADDR_W-1:0]          b_wr_addr,
    input  logic [C*DATA_W-1:0]          b_wr_data,

    // Bias SRAM: 8 x 32-bit = 256-bit word
    input  logic                         bias_wr_en,
    input  logic [BIAS_ADDR_W-1:0]       bias_wr_addr,
    input  logic [C*ACC_W-1:0]           bias_wr_data,

    // -----------------------------------------------------
    // NPU Read Interfaces (1-cycle read latency)
    // -----------------------------------------------------
    input  logic                         a_rd_en,
    input  logic [A_ADDR_W-1:0]          a_rd_addr,
    output logic signed [DATA_W-1:0]     a_vec_out [0:R-1], //a_vec_out [R] also fine but only work with SV

    input  logic                         b_rd_en,
    input  logic [B_ADDR_W-1:0]          b_rd_addr,
    output logic signed [DATA_W-1:0]     b_vec_out [0:C-1],

    input  logic                         bias_rd_en,
    input  logic [BIAS_ADDR_W-1:0]       bias_rd_addr,
    output logic signed [ACC_W-1:0]      bias_vec_out [0:C-1]
);

    // Packed read buses from SRAM instances
    logic [R*DATA_W-1:0] a_rd_word;
    logic [C*DATA_W-1:0] b_rd_word;
    logic [C*ACC_W-1:0]  bias_rd_word;

    // 1. Input Activation SRAM (A)
    sram #(
        .DATA_W (R * DATA_W),
        .DEPTH  (A_DEPTH)
    ) u_input_sram (
        .clk     (clk),
        .wr_en   (a_wr_en),
        .wr_addr (a_wr_addr),
        .wr_data (a_wr_data),
        .rd_en   (a_rd_en),
        .rd_addr (a_rd_addr),
        .rd_data (a_rd_word)
    );

    // 2. Weight SRAM (B)
    sram #(
        .DATA_W (C * DATA_W),
        .DEPTH  (B_DEPTH)
    ) u_weight_sram (
        .clk     (clk),
        .wr_en   (b_wr_en),
        .wr_addr (b_wr_addr),
        .wr_data (b_wr_data),
        .rd_en   (b_rd_en),
        .rd_addr (b_rd_addr),
        .rd_data (b_rd_word)
    );

    // 3. Bias SRAM
    sram #(
        .DATA_W (C * ACC_W),
        .DEPTH  (BIAS_DEPTH)
    ) u_bias_sram (
        .clk     (clk),
        .wr_en   (bias_wr_en),
        .wr_addr (bias_wr_addr),
        .wr_data (bias_wr_data),
        .rd_en   (bias_rd_en),
        .rd_addr (bias_rd_addr),
        .rd_data (bias_rd_word)
    );

    // -----------------------------------------------------
    // Little-Endian Lane Unpacking
    // Lane 0 is in LSBs [7:0] (or [31:0] for bias)
    // -----------------------------------------------------
    always_comb begin
        for (int i = 0; i < R; i++) begin
            a_vec_out[i] = signed'(a_rd_word[i*DATA_W +: DATA_W]);
        end
        for (int j = 0; j < C; j++) begin
            b_vec_out[j]    = signed'(b_rd_word[j*DATA_W +: DATA_W]);
            bias_vec_out[j] = signed'(bias_rd_word[j*ACC_W +: ACC_W]);
        end
    end
    
//Loop Iteration (i)	Expression (i*8 +: 8)	Exact Bit Slice Grabbed	Assigned To
//i = 0	0 +: 8	a_rd_word[7:0] (8 bits starting at 0)	a_vec_out
//i = 1	8 +: 8	a_rd_word[15:8] (8 bits starting at 8)	a_vec_out
//i = 2	16 +: 8	a_rd_word[23:16] (8 bits starting at 16)	a_vec_out
//i = 3	24 +: 8	a_rd_word[31:24] (8 bits starting at 24)	a_vec_out

endmodule
