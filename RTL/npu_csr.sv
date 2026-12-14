module tiny_npu_csr #(
    parameter int AXI_ADDR_W  = 6,    // 64B register space (0x00 .. 0x3C)
    parameter int AXI_DATA_W  = 32,
    parameter int A_ADDR_W    = 10,
    parameter int B_ADDR_W    = 10,
    parameter int BIAS_ADDR_W = 8,
    parameter int K_MAX_W     = 12
)(
    input  logic                        clk,
    input  logic                        rst_n,

    // ---------------------------------------------------------
    // AXI4-Lite Slave Interface
    // ---------------------------------------------------------
    // Write Address Channel
    input  logic [AXI_ADDR_W-1:0]       s_axil_awaddr,
    input  logic                        s_axil_awvalid,
    output logic                        s_axil_awready,

    // Write Data Channel
    input  logic [AXI_DATA_W-1:0]       s_axil_wdata,
    input  logic [(AXI_DATA_W/8)-1:0]   s_axil_wstrb,
    input  logic                        s_axil_wvalid,
    output logic                        s_axil_wready,

    // Write Response Channel
    output logic [1:0]                  s_axil_bresp,
    output logic                        s_axil_bvalid,
    input  logic                        s_axil_bready,

    // Read Address Channel
    input  logic [AXI_ADDR_W-1:0]       s_axil_araddr,
    input  logic                        s_axil_arvalid,
    output logic                        s_axil_arready,

    // Read Data Channel
    output logic [AXI_DATA_W-1:0]       s_axil_rdata,
    output logic [1:0]                  s_axil_rresp,
    output logic                        s_axil_rvalid,
    input  logic                        s_axil_rready,

    // ---------------------------------------------------------
    // Interrupt Output to Host CPU
    // ---------------------------------------------------------
    output logic                        irq_out,

    // ---------------------------------------------------------
    // Control & Configuration Outputs to tiny_npu_tile
    // ---------------------------------------------------------
    output logic                        tile_start,
    output logic                        soft_clear,
    output logic [A_ADDR_W-1:0]         a_base_addr,
    output logic [B_ADDR_W-1:0]         b_base_addr,
    output logic [BIAS_ADDR_W-1:0]      bias_addr,
    output logic [K_MAX_W-1:0]          k_len,

    output logic                        relu_en,
    output logic                        leaky_en,
    output logic                        is_signed,
    output logic signed [31:0]          scale_mult,
    output logic [4:0]                  scale_shift,

    // Status Inputs from tiny_npu_tile
    input  logic                        tile_busy,
    input  logic                        tile_done,
    input  logic                        rd_bank_valid,
    input  logic                        rd_bank_sat,

    // ---------------------------------------------------------
    // Configuration Outputs to DMA Ingress Shim
    // ---------------------------------------------------------
    output logic [1:0]                  dma_target_sel,   // 0=A, 1=B, 2=Bias
    output logic [9:0]                  dma_start_addr,
    output logic                        dma_addr_load     // 1-cycle pulse on 0x20 write
);

    // ---------------------------------------------------------
    // Address Offsets (Word-aligned)
    // ---------------------------------------------------------
    localparam logic [AXI_ADDR_W-1:0] ADDR_CTRL        = 6'h00;
    localparam logic [AXI_ADDR_W-1:0] ADDR_STATUS      = 6'h04;
    localparam logic [AXI_ADDR_W-1:0] ADDR_A_BASE      = 6'h08;
    localparam logic [AXI_ADDR_W-1:0] ADDR_B_BASE      = 6'h0C;
    localparam logic [AXI_ADDR_W-1:0] ADDR_BIAS_ADDR   = 6'h10;
    localparam logic [AXI_ADDR_W-1:0] ADDR_K_LEN       = 6'h14;
    localparam logic [AXI_ADDR_W-1:0] ADDR_PPV_CTRL    = 6'h18;
    localparam logic [AXI_ADDR_W-1:0] ADDR_PPV_SCALE   = 6'h1C;
    localparam logic [AXI_ADDR_W-1:0] ADDR_DMA_INGRESS = 6'h20;

    // ---------------------------------------------------------
    // Internal Configuration & Status Registers
    // ---------------------------------------------------------
    logic               irq_en_q;
    logic               tile_done_sticky_q;

    logic [A_ADDR_W-1:0]    a_base_q;
    logic [B_ADDR_W-1:0]    b_base_q;
    logic [BIAS_ADDR_W-1:0] bias_addr_q;
    logic [K_MAX_W-1:0]     k_len_q;

    logic               relu_en_q;
    logic               leaky_en_q;
    logic               is_signed_q;
    logic [4:0]         scale_shift_q;
    logic signed [31:0] scale_mult_q;

    logic [1:0]         dma_target_sel_q;
    logic [9:0]         dma_start_addr_q;

    // ---------------------------------------------------------
    // AXI4-Lite Write Channel Handshake (Simultaneous AW + W)
    // ---------------------------------------------------------
    logic wr_fire;
    logic [AXI_DATA_W-1:0] wr_mask;

    // Accept AW and W together when both are valid and no write response is stalled
    assign wr_fire        = s_axil_awvalid && s_axil_wvalid && (!s_axil_bvalid || s_axil_bready);
    assign s_axil_awready = wr_fire;
    assign s_axil_wready  = wr_fire;
    assign s_axil_bresp   = 2'b00; // OKAY

    // Expand byte strobes to 32-bit mask
    always_comb begin
        for (int b = 0; b < (AXI_DATA_W/8); b++) begin
            wr_mask[b*8 +: 8] = {8{s_axil_wstrb[b]}};
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s_axil_bvalid <= 1'b0;
        end else begin
            if (wr_fire)
                s_axil_bvalid <= 1'b1;
            else if (s_axil_bready)
                s_axil_bvalid <= 1'b0;
        end
    end

    // ---------------------------------------------------------
    // Register Write & Sticky Status Logic
    // ---------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tile_start         <= 1'b0;
            soft_clear         <= 1'b0;
            irq_en_q           <= 1'b0;
            tile_done_sticky_q <= 1'b0;
            a_base_q           <= '0;
            b_base_q           <= '0;
            bias_addr_q        <= '0;
            k_len_q            <= K_MAX_W'(1);
            relu_en_q          <= 1'b1;
            leaky_en_q         <= 1'b0;
            is_signed_q        <= 1'b1;
            scale_shift_q      <= 5'd0;
            scale_mult_q       <= 32'sd1;
            dma_target_sel_q   <= 2'd0;
            dma_start_addr_q   <= 10'd0;
            dma_addr_load      <= 1'b0;
        end else begin
            // Default single-cycle pulses
            tile_start    <= 1'b0;
            soft_clear    <= 1'b0;
            dma_addr_load <= 1'b0;

            // Latch hardware tile completion
            if (tile_done) begin
                tile_done_sticky_q <= 1'b1;
            end

            // Handle AXI4-Lite Register Writes
            if (wr_fire) begin
                case ({s_axil_awaddr[AXI_ADDR_W-1:2], 2'b00})
                    ADDR_CTRL: begin
                        if (s_axil_wstrb[0]) begin
                            // Guard against launching while busy
                            if (s_axil_wdata[0] && !tile_busy)
                                tile_start <= 1'b1;
                            if (s_axil_wdata[1])
                                soft_clear <= 1'b1;
                            irq_en_q <= s_axil_wdata[2];
                        end
                    end

                    ADDR_STATUS: begin
                        // Write-1-to-Clear (W1C) on tile_done_sticky
                        if (s_axil_wstrb[0] && s_axil_wdata[1]) begin
                            tile_done_sticky_q <= tile_done; // Stay 1 if new done arrives same cycle
                        end
                    end

                    ADDR_A_BASE: begin
                        a_base_q <= (a_base_q & ~wr_mask[A_ADDR_W-1:0]) |
                                    (s_axil_wdata[A_ADDR_W-1:0] & wr_mask[A_ADDR_W-1:0]);
                    end

                    ADDR_B_BASE: begin
                        b_base_q <= (b_base_q & ~wr_mask[B_ADDR_W-1:0]) |
                                    (s_axil_wdata[B_ADDR_W-1:0] & wr_mask[B_ADDR_W-1:0]);
                    end

                    ADDR_BIAS_ADDR: begin
                        bias_addr_q <= (bias_addr_q & ~wr_mask[BIAS_ADDR_W-1:0]) |
                                       (s_axil_wdata[BIAS_ADDR_W-1:0] & wr_mask[BIAS_ADDR_W-1:0]);
                    end

                    ADDR_K_LEN: begin
                        k_len_q <= (k_len_q & ~wr_mask[K_MAX_W-1:0]) |
                                   (s_axil_wdata[K_MAX_W-1:0] & wr_mask[K_MAX_W-1:0]);
                    end

                    ADDR_PPV_CTRL: begin
                        if (s_axil_wstrb[0]) begin
                            relu_en_q   <= s_axil_wdata[0];
                            leaky_en_q  <= s_axil_wdata[1];
                            is_signed_q <= s_axil_wdata[2];
                        end
                        if (s_axil_wstrb[1]) begin
                            scale_shift_q <= s_axil_wdata[12:8];
                        end
                    end

                    ADDR_PPV_SCALE: begin
                        scale_mult_q <= signed'((scale_mult_q & ~wr_mask) | (s_axil_wdata & wr_mask));
                    end

                    ADDR_DMA_INGRESS: begin
                        if (s_axil_wstrb[0]) begin
                            dma_target_sel_q <= s_axil_wdata[1:0];
                        end
                        if (s_axil_wstrb[1] || s_axil_wstrb[2]) begin
                            dma_start_addr_q <= (dma_start_addr_q & ~wr_mask[17:8]) |
                                                (s_axil_wdata[17:8] & wr_mask[17:8]);
                        end
                        dma_addr_load <= 1'b1; // Load address pointer into DMA ingress shim
                end
                default: ;
            endcase
        end
    end
end

// ---------------------------------------------------------
// AXI4-Lite Read Channel
// ---------------------------------------------------------
logic                  rd_fire;
logic [AXI_DATA_W-1:0] rd_mux;

assign rd_fire        = s_axil_arvalid && (!s_axil_rvalid || s_axil_rready);
assign s_axil_arready = rd_fire;
assign s_axil_rresp   = 2'b00; // OKAY

always_comb begin
    rd_mux = 32'd0;
    case ({s_axil_araddr[AXI_ADDR_W-1:2], 2'b00})
        ADDR_CTRL:        rd_mux = {29'd0, irq_en_q, 2'b00};
        ADDR_STATUS:      rd_mux = {28'd0, rd_bank_sat, rd_bank_valid, tile_done_sticky_q, tile_busy};
        ADDR_A_BASE:      rd_mux = {{(32-A_ADDR_W){1'b0}}, a_base_q};
        ADDR_B_BASE:      rd_mux = {{(32-B_ADDR_W){1'b0}}, b_base_q};
        ADDR_BIAS_ADDR:   rd_mux = {{(32-BIAS_ADDR_W){1'b0}}, bias_addr_q};
        ADDR_K_LEN:       rd_mux = {{(32-K_MAX_W){1'b0}}, k_len_q};
        ADDR_PPV_CTRL:    rd_mux = {19'd0, scale_shift_q, 5'd0, is_signed_q, leaky_en_q, relu_en_q};
        ADDR_PPV_SCALE:   rd_mux = 32'(scale_mult_q);
        ADDR_DMA_INGRESS: rd_mux = {14'd0, dma_start_addr_q, 6'd0, dma_target_sel_q};
        default:          rd_mux = 32'hDEAD_BEEF;
    endcase
end

always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        s_axil_rvalid <= 1'b0;
        s_axil_rdata  <= 32'd0;
    end else begin
        if (rd_fire) begin
            s_axil_rvalid <= 1'b1;
            s_axil_rdata  <= rd_mux;
        end else if (s_axil_rready) begin
            s_axil_rvalid <= 1'b0;
        end
    end
end

// ---------------------------------------------------------
// Output Assignments
// ---------------------------------------------------------
assign irq_out        = irq_en_q && tile_done_sticky_q;
assign a_base_addr    = a_base_q;
assign b_base_addr    = b_base_q;
assign bias_addr      = bias_addr_q;
assign k_len          = k_len_q;
assign relu_en        = relu_en_q;
assign leaky_en       = leaky_en_q;
assign is_signed      = is_signed_q;
assign scale_mult     = scale_mult_q;
assign scale_shift    = scale_shift_q;
assign dma_target_sel = dma_target_sel_q;
assign dma_start_addr = dma_start_addr_q;

endmodule
