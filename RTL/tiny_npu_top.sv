module tiny_npu_top #(
    parameter int R           = 4,
    parameter int C           = 8,
    parameter int DATA_W      = 8,
    parameter int ACC_W       = 32,
    parameter int A_DEPTH     = 1024,
    parameter int B_DEPTH     = 1024,
    parameter int BIAS_DEPTH  = 256,
    parameter int AXI_ADDR_W  = 6,
    parameter int AXI_DATA_W  = 32,
    parameter int AXIS_DATA_W = 64,
    parameter int K_MAX_W     = 12
)(
    input  logic                        clk,
    input  logic                        rst_n,

    // AXI4-Lite Slave (CSR Control & Status)
    input  logic [AXI_ADDR_W-1:0]       s_axil_awaddr,
    input  logic                        s_axil_awvalid,
    output logic                        s_axil_awready,
    input  logic [AXI_DATA_W-1:0]       s_axil_wdata,
    input  logic [(AXI_DATA_W/8)-1:0]   s_axil_wstrb,
    input  logic                        s_axil_wvalid,
    output logic                        s_axil_wready,
    output logic [1:0]                  s_axil_bresp,
    output logic                        s_axil_bvalid,
    input  logic                        s_axil_bready,
    input  logic [AXI_ADDR_W-1:0]       s_axil_araddr,
    input  logic                        s_axil_arvalid,
    output logic                        s_axil_arready,
    output logic [AXI_DATA_W-1:0]       s_axil_rdata,
    output logic [1:0]                  s_axil_rresp,
    output logic                        s_axil_rvalid,
    input  logic                        s_axil_rready,

    // Interrupt
    output logic                        irq_out,

    // AXI4-Stream Slave (DMA Ingress)
    input  logic [AXIS_DATA_W-1:0]      s_axis_tdata,
    input  logic                        s_axis_tvalid,
    output logic                        s_axis_tready,
    input  logic                        s_axis_tlast,

    // AXI4-Stream Master (DMA Egress)
    output logic [AXIS_DATA_W-1:0]      m_axis_tdata,
    output logic                        m_axis_tvalid,
    input  logic                        m_axis_tready,
    output logic                        m_axis_tlast
);

    localparam int A_ADDR_W    = $clog2(A_DEPTH);
    localparam int B_ADDR_W    = $clog2(B_DEPTH);
    localparam int BIAS_ADDR_W = $clog2(BIAS_DEPTH);
    localparam int ROW_W       = $clog2(R);

    // CSR <-> Tile Wires
    logic                   tile_start, soft_clear;
    logic [A_ADDR_W-1:0]    a_base_addr;
    logic [B_ADDR_W-1:0]    b_base_addr;
    logic [BIAS_ADDR_W-1:0] bias_addr;
    logic [K_MAX_W-1:0]     k_len;
    logic                   tile_busy, tile_done;

    logic                   relu_en, leaky_en, is_signed;
    logic signed [31:0]     scale_mult;
    logic [4:0]             scale_shift;

    // CSR <-> DMA Shim Wires
    logic [1:0]             dma_target_sel;
    logic [9:0]             dma_start_addr;
    logic                   dma_addr_load;

    // DMA Shim <-> Tile SRAM Wires
    logic                   a_wr_en, b_wr_en, bias_wr_en;
    logic [A_ADDR_W-1:0]    a_wr_addr;
    logic [R*DATA_W-1:0]    a_wr_data;
    logic [B_ADDR_W-1:0]    b_wr_addr;
    logic [C*DATA_W-1:0]    b_wr_data;
    logic [BIAS_ADDR_W-1:0] bias_wr_addr;
    logic [C*ACC_W-1:0]     bias_wr_data;

    // Tile Ping-Pong Output <-> DMA Shim Wires
    logic                   rd_bank_valid, rd_bank_sat;
    logic [ROW_W-1:0]       rd_row_addr;
    logic                   rd_en;
    logic [C*DATA_W-1:0]    rd_data_out;
    logic                   rd_bank_done_ack;

    // 1. AXI4-Lite CSR Register Block
    tiny_npu_csr #(
        .AXI_ADDR_W  (AXI_ADDR_W),
        .AXI_DATA_W  (AXI_DATA_W),
        .A_ADDR_W    (A_ADDR_W),
        .B_ADDR_W    (B_ADDR_W),
        .BIAS_ADDR_W (BIAS_ADDR_W),
        .K_MAX_W     (K_MAX_W)
    ) u_csr (
        .clk            (clk),
        .rst_n          (rst_n),
        .s_axil_awaddr  (s_axil_awaddr),
        .s_axil_awvalid (s_axil_awvalid),
        .s_axil_awready (s_axil_awready),
        .s_axil_wdata   (s_axil_wdata),
        .s_axil_wstrb   (s_axil_wstrb),
        .s_axil_wvalid  (s_axil_wvalid),
        .s_axil_wready  (s_axil_wready),
        .s_axil_bresp   (s_axil_bresp),
        .s_axil_bvalid  (s_axil_bvalid),
        .s_axil_bready  (s_axil_bready),
        .s_axil_araddr  (s_axil_araddr),
        .s_axil_arvalid (s_axil_arvalid),
        .s_axil_arready (s_axil_arready),
        .s_axil_rdata   (s_axil_rdata),
        .s_axil_rresp   (s_axil_rresp),
        .s_axil_rvalid  (s_axil_rvalid),
        .s_axil_rready  (s_axil_rready),
        .irq_out        (irq_out),
        .tile_start     (tile_start),
        .soft_clear     (soft_clear),
        .a_base_addr    (a_base_addr),
        .b_base_addr    (b_base_addr),
        .bias_addr      (bias_addr),
        .k_len          (k_len),
        .relu_en        (relu_en),
        .leaky_en       (leaky_en),
        .is_signed      (is_signed),
        .scale_mult     (scale_mult),
        .scale_shift    (scale_shift),
        .tile_busy      (tile_busy),
        .tile_done      (tile_done),
        .rd_bank_valid  (rd_bank_valid),
        .rd_bank_sat    (rd_bank_sat),
        .dma_target_sel (dma_target_sel),
        .dma_start_addr (dma_start_addr),
        .dma_addr_load  (dma_addr_load)
    );

    // 2. AXI4-Stream DMA Ingress / Egress Shim
    tiny_npu_dma_shim #(
        .R           (R),
        .C           (C),
        .DATA_W      (DATA_W),
        .ACC_W       (ACC_W),
        .AXIS_DATA_W (AXIS_DATA_W),
        .A_ADDR_W    (A_ADDR_W),
        .B_ADDR_W    (B_ADDR_W),
        .BIAS_ADDR_W (BIAS_ADDR_W),
        .ROW_W       (ROW_W)
    ) u_dma_shim (
        .clk              (clk),
        .rst_n            (rst_n),
        .soft_clear       (soft_clear),
        .dma_target_sel   (dma_target_sel),
        .dma_start_addr   (dma_start_addr),
        .dma_addr_load    (dma_addr_load),
        .s_axis_tdata     (s_axis_tdata),
        .s_axis_tvalid    (s_axis_tvalid),
        .s_axis_tready    (s_axis_tready),
        .s_axis_tlast     (s_axis_tlast),
        .a_wr_en          (a_wr_en),
        .a_wr_addr        (a_wr_addr),
        .a_wr_data        (a_wr_data),
        .b_wr_en          (b_wr_en),
        .b_wr_addr        (b_wr_addr),
        .b_wr_data        (b_wr_data),
        .bias_wr_en       (bias_wr_en),
        .bias_wr_addr     (bias_wr_addr),
        .bias_wr_data     (bias_wr_data),
        .rd_bank_valid    (rd_bank_valid),
        .rd_row_addr      (rd_row_addr),
        .rd_en            (rd_en),
        .rd_data_out      (rd_data_out),
        .rd_bank_done_ack (rd_bank_done_ack),
        .m_axis_tdata     (m_axis_tdata),
        .m_axis_tvalid    (m_axis_tvalid),
        .m_axis_tready    (m_axis_tready),
        .m_axis_tlast     (m_axis_tlast)
    );

    // 3. Core Compute Tile
    tiny_npu_tile #(
        .R           (R),
        .C           (C),
        .DATA_W      (DATA_W),
        .ACC_W       (ACC_W),
        .A_DEPTH     (A_DEPTH),
        .B_DEPTH     (B_DEPTH),
        .BIAS_DEPTH  (BIAS_DEPTH),
        .A_ADDR_W    (A_ADDR_W),
        .B_ADDR_W    (B_ADDR_W),
        .BIAS_ADDR_W (BIAS_ADDR_W),
        .K_MAX_W     (K_MAX_W),
        .ROW_W       (ROW_W)
    ) u_tile (
        .clk              (clk),
        .rst_n            (rst_n),
        .soft_clear       (soft_clear),
        .tile_start       (tile_start),
        .a_base_addr      (a_base_addr),
        .b_base_addr      (b_base_addr),
        .bias_addr        (bias_addr),
        .k_len            (k_len),
        .tile_busy        (tile_busy),
        .tile_done        (tile_done),
        .relu_en          (relu_en),
        .leaky_en         (leaky_en),
        .is_signed        (is_signed),
        .scale_mult       (scale_mult),
        .scale_shift      (scale_shift),
        .a_wr_en          (a_wr_en),
        .a_wr_addr        (a_wr_addr),
        .a_wr_data        (a_wr_data),
        .b_wr_en          (b_wr_en),
        .b_wr_addr        (b_wr_addr),
        .b_wr_data        (b_wr_data),
        .bias_wr_en       (bias_wr_en),
        .bias_wr_addr     (bias_wr_addr),
        .bias_wr_data     (bias_wr_data),
        .rd_bank_valid    (rd_bank_valid),
        .rd_bank_sat      (rd_bank_sat),
        .rd_row_addr      (rd_row_addr),
        .rd_en            (rd_en),
        .rd_data_out      (rd_data_out),
        .rd_bank_done_ack (rd_bank_done_ack)
    );

endmodule
