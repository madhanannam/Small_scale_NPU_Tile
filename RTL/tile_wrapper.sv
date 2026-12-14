module tiny_npu_tile #(
    parameter int R           = 4,
    parameter int C           = 8,
    parameter int DATA_W      = 8,
    parameter int ACC_W       = 32,
    parameter int A_DEPTH     = 1024,
    parameter int B_DEPTH     = 1024,
    parameter int BIAS_DEPTH  = 256,
    parameter int A_ADDR_W    = $clog2(A_DEPTH),
    parameter int B_ADDR_W    = $clog2(B_DEPTH),
    parameter int BIAS_ADDR_W = $clog2(BIAS_DEPTH),
    parameter int K_MAX_W     = 12,
    parameter int ROW_W       = $clog2(R)
)(
    input  logic                         clk,
    input  logic                         rst_n,
    input  logic                         soft_clear,      // Resets ping-pong buffer pointers

    // ---------------------------------------------------------
    // 1. Tile Execution Control & Status (From/To CSR Block)
    // ---------------------------------------------------------
    input  logic                         tile_start,
    input  logic [A_ADDR_W-1:0]          a_base_addr,
    input  logic [B_ADDR_W-1:0]          b_base_addr,
    input  logic [BIAS_ADDR_W-1:0]       bias_addr,
    input  logic [K_MAX_W-1:0]           k_len,
    output logic                         tile_busy,
    output logic                         tile_done,

    // Post-Processing Vector Configuration (From CSR Block)
    input  logic                         relu_en,
    input  logic                         leaky_en,
    input  logic                         is_signed,
    input  logic signed [31:0]           scale_mult,
    input  logic [4:0]                   scale_shift,

    // ---------------------------------------------------------
    // 2. Front-End SRAM Write Ports (From DMA Ingress)
    // ---------------------------------------------------------
    input  logic                         a_wr_en,
    input  logic [A_ADDR_W-1:0]          a_wr_addr,
    input  logic [R*DATA_W-1:0]          a_wr_data,

    input  logic                         b_wr_en,
    input  logic [B_ADDR_W-1:0]          b_wr_addr,
    input  logic [C*DATA_W-1:0]          b_wr_data,

    input  logic                         bias_wr_en,
    input  logic [BIAS_ADDR_W-1:0]       bias_wr_addr,
    input  logic [C*ACC_W-1:0]           bias_wr_data,

    // ---------------------------------------------------------
    // 3. Ping-Pong Output SRAM Consumer Interface (To DMA Egress / Host)
    // ---------------------------------------------------------
    output logic                         rd_bank_valid,
    output logic                         rd_bank_sat,
    input  logic [ROW_W-1:0]             rd_row_addr,
    input  logic                         rd_en,
    output logic [C*DATA_W-1:0]          rd_data_out,
    input  logic                         rd_bank_done_ack
);

    // ---------------------------------------------------------
    // Internal Interconnect Signals
    // ---------------------------------------------------------
    // SRAM <-> Controller
    logic                   a_rd_en, b_rd_en, bias_rd_en;
    logic [A_ADDR_W-1:0]    a_rd_addr;
    logic [B_ADDR_W-1:0]    b_rd_addr;
    logic [BIAS_ADDR_W-1:0] bias_rd_addr;

    // SRAM -> Datapath
    logic signed [DATA_W-1:0] a_sram_vec    [0:R-1];
    logic signed [DATA_W-1:0] b_sram_vec    [0:C-1];
    logic signed [ACC_W-1:0]  bias_sram_vec [0:C-1];

    // Gated Inputs & Valids -> Systolic Array
    logic signed [DATA_W-1:0] sa_act_in          [R];
    logic                     sa_act_valid_in    [R];
    logic signed [DATA_W-1:0] sa_weight_in       [C];
    logic                     sa_weight_valid_in [C];

    // Controller <-> Systolic Array / Ping-Pong Handshake
    logic clear_acc;
    logic en_in;
    logic feed_valid;
    logic drain_en;
    logic drain_req_unused;
    logic ppv_ready;

    // Systolic Array -> Post-Processing Vector Unit
    logic signed [ACC_W-1:0] sa_acc_out       [C];
    logic                    sa_acc_valid_out [C];

    // Post-Processing Vector Unit -> Ping-Pong Output SRAM
    logic        ppv_valid_out;
    logic [7:0]  ppv_data_vec [C];
    logic        ppv_sat_vec  [C];

    logic [C*DATA_W-1:0] ppv_data_packed;
    logic                ppv_sat_any;
    
    // Reduce all C column valid bits so none are left unread
    logic sa_drain_valid_all;
    always_comb begin
        sa_drain_valid_all = 1'b1;
        for (int j = 0; j < C; j++) begin
            sa_drain_valid_all &= sa_acc_valid_out[j];  //we are reading only valid data
        end
    end

    // ---------------------------------------------------------
    // 1. Front-End SRAM Bank (Input A, Weight B, Bias)
    // ---------------------------------------------------------
    tiny_npu_frontend_srams #(
        .R          (R),
        .C          (C),
        .DATA_W     (DATA_W),
        .ACC_W      (ACC_W),
        .A_DEPTH    (A_DEPTH),
        .B_DEPTH    (B_DEPTH),
        .BIAS_DEPTH (BIAS_DEPTH)
    ) u_frontend_srams (
        .clk          (clk),
        .a_wr_en      (a_wr_en),
        .a_wr_addr    (a_wr_addr),
        .a_wr_data    (a_wr_data),
        .b_wr_en      (b_wr_en),
        .b_wr_addr    (b_wr_addr),
        .b_wr_data    (b_wr_data),
        .bias_wr_en   (bias_wr_en),
        .bias_wr_addr (bias_wr_addr),
        .bias_wr_data (bias_wr_data),
        .a_rd_en      (a_rd_en),
        .a_rd_addr    (a_rd_addr),
        .a_vec_out    (a_sram_vec),
        .b_rd_en      (b_rd_en),
        .b_rd_addr    (b_rd_addr),
        .b_vec_out    (b_sram_vec),
        .bias_rd_en   (bias_rd_en),
        .bias_rd_addr (bias_rd_addr),
        .bias_vec_out (bias_sram_vec)
    );

    // ---------------------------------------------------------
    // 2. Tile Execution Control FSM
    // ---------------------------------------------------------
    tiny_npu_tile_ctrl #(
        .R           (R),
        .C           (C),
        .A_ADDR_W    (A_ADDR_W),
        .B_ADDR_W    (B_ADDR_W),
        .BIAS_ADDR_W (BIAS_ADDR_W),
        .K_MAX_W     (K_MAX_W)
    ) u_tile_ctrl (
        .clk          (clk),
        .rst_n        (rst_n),
        .tile_start   (tile_start),
        .a_base_addr  (a_base_addr),
        .b_base_addr  (b_base_addr),
        .bias_addr    (bias_addr),
        .k_len        (k_len),
        .tile_busy    (tile_busy),
        .tile_done    (tile_done),
        .a_rd_en      (a_rd_en),
        .a_rd_addr    (a_rd_addr),
        .b_rd_en      (b_rd_en),
        .b_rd_addr    (b_rd_addr),
        .bias_rd_en   (bias_rd_en),
        .bias_rd_addr (bias_rd_addr),
        .clear_acc    (clear_acc),
        .en_in        (en_in),
        .feed_valid   (feed_valid),
        .drain_en     (drain_en),
        .drain_req    (),
        .drain_ready  (ppv_ready)
    );

    // ---------------------------------------------------------
    // Drive Systolic Array Inputs & Valids (Zero-Gated on FLUSH)
    // ---------------------------------------------------------
    always_comb begin
        for (int i = 0; i < R; i++) begin
            sa_act_in[i]       = feed_valid ? a_sram_vec[i] : '0;
            sa_act_valid_in[i] = feed_valid;
        end
        for (int j = 0; j < C; j++) begin
            sa_weight_in[j]       = feed_valid ? b_sram_vec[j] : '0;
            sa_weight_valid_in[j] = feed_valid;
        end
    end

    // ---------------------------------------------------------
    // 3. Output-Stationary Systolic Array (4 x 8)
    // ---------------------------------------------------------
    systolic_array_os #(
        .R      (R),
        .C      (C),
        .DATA_W (DATA_W),
        .ACC_W  (ACC_W)
    ) u_systolic_array (
        .clk_in               (clk),
        .rst_n_in             (rst_n),
        .en_in                (en_in),
        .clear_acc_in         (clear_acc),
        .drain_en_in          (drain_en),
        .act_in               (sa_act_in),
        .act_valid_in         (sa_act_valid_in),
        .weight_in            (sa_weight_in),
        .weight_valid_in      (sa_weight_valid_in),
        .acc_result_out       (sa_acc_out),
        .acc_result_valid_out (sa_acc_valid_out)
    );

    // ---------------------------------------------------------
    // 4. Post-Processing Vector Unit (8 Lanes)
    // ---------------------------------------------------------
    post_proc_vector #(
        .LANES (C)
    ) u_post_proc_vec (
        .clk         (clk),
        .rst_n       (rst_n),
        .valid_in    (sa_drain_valid_all), // All C columns drain in lockstep
        .valid_out   (ppv_valid_out),
        .relu_en     (relu_en),
        .leaky_en    (leaky_en),
        .is_signed   (is_signed),
        .scale_mult  (scale_mult),
        .scale_shift (scale_shift),
        .systolic_in (sa_acc_out),
        .bias_in     (bias_sram_vec),
        .data_out    (ppv_data_vec),
        .sat_flag    (ppv_sat_vec)
    );

    // ---------------------------------------------------------
    // Pack PPV Output Lanes & Reduce Saturation Flag
    // ---------------------------------------------------------
    always_comb begin
        ppv_sat_any = 1'b0;
        for (int j = 0; j < C; j++) begin
            ppv_data_packed[j*DATA_W +: DATA_W] = ppv_data_vec[j];
            ppv_sat_any |= ppv_sat_vec[j];
        end
    end

    // ---------------------------------------------------------
    // 5. Ping-Pong Output SRAM Buffer
    // ---------------------------------------------------------
    ping_pong_output_sram #(
        .R      (R),
        .C      (C),
        .DATA_W (DATA_W),
        .ROW_W  (ROW_W)
    ) u_ping_pong_out (
        .clk              (clk),
        .rst_n            (rst_n),
        .clear_i          (soft_clear),
        .ppv_valid_in     (ppv_valid_out),
        .ppv_data_in      (ppv_data_packed),
        .ppv_sat_in       (ppv_sat_any),
        .ppv_ready        (ppv_ready),
        .rd_bank_valid    (rd_bank_valid),
        .rd_bank_sat      (rd_bank_sat),
        .rd_row_addr      (rd_row_addr),
        .rd_en            (rd_en),
        .rd_data_out      (rd_data_out),
        .rd_bank_done_ack (rd_bank_done_ack)
    );

endmodule
