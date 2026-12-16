`timescale 1ns / 1ps

module tb_tiny_npu_top_3;

    // ---------------------------------------------------------
    // Parameters
    // ---------------------------------------------------------
    localparam int R           = 4;
    localparam int C           = 8;
    localparam int DATA_W      = 8;
    localparam int ACC_W       = 32;
    localparam int A_DEPTH     = 1024;
    localparam int B_DEPTH     = 1024;
    localparam int BIAS_DEPTH  = 256;
    localparam int AXI_ADDR_W  = 6;
    localparam int AXI_DATA_W  = 32;
    localparam int AXIS_DATA_W = 64;
    localparam int K_MAX_W     = 12;
    localparam int MAX_K       = 512; //16 is ideal but can keep 512 for test purpose to read big matrices

    // CSR Offsets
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
    // DUT Top-Level Ports
    // ---------------------------------------------------------
    logic                      clk;
    logic                      rst_n;

    // AXI4-Lite Slave
    logic [AXI_ADDR_W-1:0]     s_axil_awaddr;
    logic                      s_axil_awvalid;
    logic                      s_axil_awready;
    logic [AXI_DATA_W-1:0]     s_axil_wdata;
    logic [(AXI_DATA_W/8)-1:0] s_axil_wstrb;
    logic                      s_axil_wvalid;
    logic                      s_axil_wready;
    logic [1:0]                s_axil_bresp;
    logic                      s_axil_bvalid;
    logic                      s_axil_bready;
    logic [AXI_ADDR_W-1:0]     s_axil_araddr;
    logic                      s_axil_arvalid;
    logic                      s_axil_arready;
    logic [AXI_DATA_W-1:0]     s_axil_rdata;
    logic [1:0]                s_axil_rresp;
    logic                      s_axil_rvalid;
    logic                      s_axil_rready;

    // Interrupt
    logic                      irq_out;

    // AXI4-Stream Slave (Ingress)
    logic [AXIS_DATA_W-1:0]    s_axis_tdata;
    logic                      s_axis_tvalid;
    logic                      s_axis_tready;
    logic                      s_axis_tlast;

    // AXI4-Stream Master (Egress)
    logic [AXIS_DATA_W-1:0]    m_axis_tdata;
    logic                      m_axis_tvalid;
    logic                      m_axis_tready;
    logic                      m_axis_tlast;

    // ---------------------------------------------------------
    // Stimulus, Golden Reference & Raw Stream Capture Buffers
    // ---------------------------------------------------------
    logic signed [7:0]  mat_a         [0:R-1][0:MAX_K-1];
    logic signed [7:0]  mat_b         [0:MAX_K-1][0:C-1];
    logic signed [31:0] vec_bias      [0:C-1];

    // Raw 64-bit AXI4-Stream beats sent & received
    logic [63:0]        sent_a_beats  [0:MAX_K-1];
    logic [63:0]        sent_b_beats  [0:MAX_K-1];
    logic [63:0]        sent_bias_beats[0:3];
    logic [63:0]        rx_egress_beats[0:R-1];

    // Golden Intermediate & Final Values
    logic signed [31:0] exp_acc       [0:R-1][0:C-1];
    logic signed [31:0] exp_bias_add  [0:R-1][0:C-1];
    logic signed [31:0] exp_act       [0:R-1][0:C-1];
    logic signed [7:0]  exp_out       [0:R-1][0:C-1];
    logic signed [7:0]  got_egress    [0:R-1][0:C-1];

    // ---------------------------------------------------------
    // Hardware Sub-Block Capture Buffers (Snoopers)
    // ---------------------------------------------------------
    bit                 mon_clear;
    int                 sram_a_beats, sram_b_beats, sram_bias_beats;
    logic signed [7:0]  hw_sram_a     [0:MAX_K-1][0:R-1];
    logic signed [7:0]  hw_sram_b     [0:MAX_K-1][0:C-1];
    logic signed [31:0] hw_sram_bias  [0:C-1];

    int                 sa_drain_row_cnt;
    logic signed [31:0] hw_sa_acc     [0:R-1][0:C-1];

    int                 ppv_out_row_cnt;
    logic signed [7:0]  hw_ppv_out    [0:R-1][0:C-1];
    logic               hw_ppv_sat    [0:R-1][0:C-1];

    int                 pp_wr_row_cnt;
    logic signed [7:0]  hw_pp_sram    [0:R-1][0:C-1];

    int tests_passed = 0;
    int tests_failed = 0;

    // ---------------------------------------------------------
    // Clock Generation (100 MHz)
    // ---------------------------------------------------------
    initial clk = 1'b0;
    always #5 clk = ~clk;

    // ---------------------------------------------------------
    // DUT Instantiation
    // ---------------------------------------------------------
    tiny_npu_top #(
        .R           (R),
        .C           (C),
        .DATA_W      (DATA_W),
        .ACC_W       (ACC_W),
        .A_DEPTH     (A_DEPTH),
        .B_DEPTH     (B_DEPTH),
        .BIAS_DEPTH  (BIAS_DEPTH),
        .AXI_ADDR_W  (AXI_ADDR_W),
        .AXI_DATA_W  (AXI_DATA_W),
        .AXIS_DATA_W (AXIS_DATA_W),
        .K_MAX_W     (K_MAX_W)
    ) dut (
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
        .s_axis_tdata   (s_axis_tdata),
        .s_axis_tvalid  (s_axis_tvalid),
        .s_axis_tready  (s_axis_tready),
        .s_axis_tlast   (s_axis_tlast),
        .m_axis_tdata   (m_axis_tdata),
        .m_axis_tvalid  (m_axis_tvalid),
        .m_axis_tready  (m_axis_tready),
        .m_axis_tlast   (m_axis_tlast)
    );

    // ---------------------------------------------------------
    // Hierarchical Sub-Block Hardware Monitors
    // ---------------------------------------------------------
    logic a_rd_en_d, b_rd_en_d, bias_rd_en_d;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n || mon_clear) begin
            a_rd_en_d        <= 1'b0;
            b_rd_en_d        <= 1'b0;
            bias_rd_en_d     <= 1'b0;
            sram_a_beats     <= 0;
            sram_b_beats     <= 0;
            sram_bias_beats  <= 0;
            sa_drain_row_cnt <= 0;
            ppv_out_row_cnt  <= 0;
            pp_wr_row_cnt    <= 0;
        end else begin
            a_rd_en_d    <= dut.u_tile.u_frontend_srams.a_rd_en;
            b_rd_en_d    <= dut.u_tile.u_frontend_srams.b_rd_en;
            bias_rd_en_d <= dut.u_tile.u_frontend_srams.bias_rd_en;

            if (a_rd_en_d && sram_a_beats < MAX_K) begin
                for (int i = 0; i < R; i++)
                    hw_sram_a[sram_a_beats][i] <= dut.u_tile.u_frontend_srams.a_vec_out[i];
                sram_a_beats <= sram_a_beats + 1;
            end
            if (b_rd_en_d && sram_b_beats < MAX_K) begin
                for (int j = 0; j < C; j++)
                    hw_sram_b[sram_b_beats][j] <= dut.u_tile.u_frontend_srams.b_vec_out[j];
                sram_b_beats <= sram_b_beats + 1;
            end
            if (bias_rd_en_d && sram_bias_beats == 0) begin
                for (int j = 0; j < C; j++)
                    hw_sram_bias[j] <= dut.u_tile.u_frontend_srams.bias_vec_out[j];
                sram_bias_beats <= 1;
            end

            // Bottom row (Row 3) exits systolic array first
            if (dut.u_tile.u_systolic_array.acc_result_valid_out[0] && sa_drain_row_cnt < R) begin
                int target_row;
                target_row = (R - 1) - sa_drain_row_cnt;
                for (int j = 0; j < C; j++)
                    hw_sa_acc[target_row][j] <= dut.u_tile.u_systolic_array.acc_result_out[j];
                sa_drain_row_cnt <= sa_drain_row_cnt + 1;
            end

            if (dut.u_tile.u_post_proc_vec.valid_out && ppv_out_row_cnt < R) begin
                int target_row;
                target_row = (R - 1) - ppv_out_row_cnt;
                for (int j = 0; j < C; j++) begin
                    hw_ppv_out[target_row][j] <= signed'(dut.u_tile.u_post_proc_vec.data_out[j]);
                    hw_ppv_sat[target_row][j] <= dut.u_tile.u_post_proc_vec.sat_flag[j];
                end
                ppv_out_row_cnt <= ppv_out_row_cnt + 1;
            end

            if (dut.u_tile.u_ping_pong_out.ppv_valid_in && dut.u_tile.u_ping_pong_out.ppv_ready && pp_wr_row_cnt < R) begin
                int target_row;
                target_row = (R - 1) - pp_wr_row_cnt;
                for (int j = 0; j < C; j++)
                    hw_pp_sram[target_row][j] <= signed'(dut.u_tile.u_ping_pong_out.ppv_data_in[j*8 +: 8]);
                pp_wr_row_cnt <= pp_wr_row_cnt + 1;
            end
        end
    end

    // ---------------------------------------------------------
    // AXI4-Lite Tasks (Supports Custom Byte Strobes)
    // ---------------------------------------------------------
    task automatic axil_write_strb(
        input logic [AXI_ADDR_W-1:0] addr,
        input logic [31:0]           data,
        input logic [3:0]            strb
    );
        begin
            @(posedge clk);
            s_axil_awaddr  <= addr;
        s_axil_awvalid <= 1'b1;
        s_axil_wdata   <= data;
        s_axil_wstrb   <= strb;
        s_axil_wvalid  <= 1'b1;
        s_axil_bready  <= 1'b1;
        wait (s_axil_awready && s_axil_wready);
        @(posedge clk);
        s_axil_awvalid <= 1'b0;
        s_axil_wvalid  <= 1'b0;
        wait (s_axil_bvalid);
        @(posedge clk);
        s_axil_bready  <= 1'b0;
    end
endtask

task automatic axil_write(input logic [AXI_ADDR_W-1:0] addr, input logic [31:0] data);
    axil_write_strb(addr, data, 4'hF);
endtask

task automatic axil_read(input logic [AXI_ADDR_W-1:0] addr, output logic [31:0] data);
    begin
        @(posedge clk);
        s_axil_araddr  <= addr;
        s_axil_arvalid <= 1'b1;
        s_axil_rready  <= 1'b1;
        wait (s_axil_arready);
        @(posedge clk);
        s_axil_arvalid <= 1'b0;
        wait (s_axil_rvalid);
        data = s_axil_rdata;
        @(posedge clk);
        s_axil_rready  <= 1'b0;
    end
endtask

// ---------------------------------------------------------
// AXI4-Stream Ingress Task (Supports Optional Idle Bubbles)
// ---------------------------------------------------------
task automatic axis_send_beat(
    input logic [63:0] data,
    input logic        last,
    input int          bubble_cycles
);
    begin
        if (bubble_cycles > 0) begin
            s_axis_tvalid <= 1'b0;
            repeat (bubble_cycles) @(posedge clk);
        end
        s_axis_tdata  <= data;
        s_axis_tvalid <= 1'b1;
        s_axis_tlast  <= last;
        do begin
            @(posedge clk);
        end while (!s_axis_tready);
        s_axis_tvalid <= 1'b0;
        s_axis_tlast  <= 1'b0;
    end
endtask

// ---------------------------------------------------------
// Golden Reference Helper (Matches post_proc_vector Spec)
// ---------------------------------------------------------
function automatic logic signed [7:0] golden_ppv(
    input  logic signed [31:0] acc,
    input  logic signed [31:0] bias,
    input  logic               relu_en,
    input  logic               leaky_en,
    input  logic               is_signed,
    input  logic signed [31:0] scale_mult,
    input  logic [4:0]         scale_shift,
    output logic signed [31:0] bias_add_dbg,
    output logic signed [31:0] act_dbg
);
    logic signed [31:0] biased;
    logic signed [31:0] activated;
    logic signed [63:0] prod, shifted;
    logic [63:0]        u_prod, u_shifted;
    logic signed [7:0]  clamped;
    begin
        biased       = acc + bias;
        bias_add_dbg = biased;

        if (relu_en && is_signed && biased[31])
            activated = leaky_en ? (biased >>> 2) : 32'sd0;
        else
            activated = biased;
        act_dbg = activated;

        if (is_signed) begin
            prod    = 64'(activated) * 64'(scale_mult);
            shifted = (scale_shift > 5'd0) ?
                      ((prod + (64'sd1 <<< (scale_shift - 5'd1))) >>> scale_shift) : prod;
            if (shifted > 64'sd127)       clamped = 8'sd127;
            else if (shifted < -64'sd128) clamped = -8'sd128;
            else                          clamped = shifted[7:0];
        end else begin
            u_prod    = {32'd0, activated} * 64'(unsigned'(scale_mult));
            u_shifted = (scale_shift > 5'd0) ?
                        ((u_prod + (64'd1 << (scale_shift - 5'd1))) >> scale_shift) : u_prod;
            clamped   = (u_shifted > 64'd255) ? 8'hFF : u_shifted[7:0];
        end
        return clamped;
    end
endfunction

    // ---------------------------------------------------------
    // Full Matrix Display (All Sub-Blocks) + Right-Side Cell Trace
    // ---------------------------------------------------------
    task automatic display_end_to_end_trace_and_verify(
        input  int k_len,
        input  bit is_signed,
        input  int trace_r,
        input  int trace_c,
        output int total_mismatches
    );
        int sa_err, ppv_err, egress_err;
        begin
            sa_err     = 0;
            ppv_err    = 0;
            egress_err = 0;

            // =================================================
            // SUB-BLOCK 1: FRONT-END SRAMS (Full A, B, Bias Matrices)
            // =================================================
            $display("\n  [SUB-BLOCK 1: u_frontend_srams] Full Matrices Read Out (Left)   |   Horizontal Cell Trace Y[%0d][%0d] (Right)", trace_r, trace_c);
            $display("    --- Matrix A (%0dx%0d, Signed Decimal) ---", R, k_len);
            for (int i = 0; i < R; i++) begin
                $write("    Row %0d: [ ", i);
                for (int k = 0; k < k_len; k++) $write("%4d ", hw_sram_a[k][i]);
                if (i == trace_r)
                    $display("]   | TRACE A_row[%0d] -> Feeds PE(%0d,%0d)", trace_r, trace_r, trace_c);
                else
                    $display("]");
            end

            $display("    --- Matrix B (%0dx%0d, Signed Decimal) ---", k_len, C);
            for (int k = 0; k < k_len; k++) begin
                $write("    Row %0d: [ ", k);
                for (int j = 0; j < C; j++) $write("%4d ", hw_sram_b[k][j]);
                $display("]   | TRACE B[k=%0d][%0d] = %4d (A[%0d][%0d]=%4d)",
                         k, trace_c, hw_sram_b[k][trace_c], trace_r, k, hw_sram_a[k][trace_r]);
            end

            $display("    --- Bias Vector (1x%0d, Signed Decimal) ---", C);
            $write("    Bias : [ ");
            for (int j = 0; j < C; j++) $write("%6d ", hw_sram_bias[j]);
            $display("]   | TRACE Bias[%0d] = %6d", trace_c, hw_sram_bias[trace_c]);

            // =================================================
            // SUB-BLOCK 2: SYSTOLIC ARRAY (Full 4x8 INT32 Matrix)
            // =================================================
            $display("\n  [SUB-BLOCK 2: u_systolic_array] Full 4x8 INT32 Accumulators (Left)   |   Horizontal Cell Trace Y[%0d][%0d] (Right)", trace_r, trace_c);
            for (int i = 0; i < R; i++) begin
                $write("    Row %0d EXP: [ ", i);
                for (int j = 0; j < C; j++) $write("%7d ", exp_acc[i][j]);
                if (i == trace_r)
                    $display("]   | TRACE PE(%0d,%0d) EXP_ACC = %8d", trace_r, trace_c, exp_acc[trace_r][trace_c]);
                else
                    $display("]");

                $write("    Row %0d GOT: [ ", i);
                for (int j = 0; j < C; j++) begin
                    $write("%7d ", hw_sa_acc[i][j]);
                    if (hw_sa_acc[i][j] !== exp_acc[i][j]) sa_err++;
                end
                if (i == trace_r)
                    $display("]   | TRACE PE(%0d,%0d) GOT_ACC = %8d --> [%s]",
                             trace_r, trace_c, hw_sa_acc[trace_r][trace_c],
                             (hw_sa_acc[trace_r][trace_c] === exp_acc[trace_r][trace_c]) ? "PASS" : "FAIL");
                else
                    $display("]");
            end

            // =================================================
            // SUB-BLOCK 3: POST-PROCESSING VECTOR (Full 4x8 Matrix)
            // =================================================
            $display("\n  [SUB-BLOCK 3: u_post_proc_vec] Full 4x8 Quantized Output (Left)   |   Horizontal Cell Trace Y[%0d][%0d] (Right)", trace_r, trace_c);
            for (int i = 0; i < R; i++) begin
                $write("    Row %0d EXP: [ ", i);
                for (int j = 0; j < C; j++)
                    $write("%4d ", is_signed ? int'(exp_out[i][j]) : int'(unsigned'(exp_out[i][j])));
                if (i == trace_r)
                    $display("]   | TRACE PPV[%0d]: +Bias=%7d -> ReLU=%7d -> EXP=%4d",
                             trace_c, exp_bias_add[trace_r][trace_c], exp_act[trace_r][trace_c],
                             is_signed ? int'(exp_out[trace_r][trace_c]) : int'(unsigned'(exp_out[trace_r][trace_c])));
                else
                    $display("]");

                $write("    Row %0d GOT: [ ", i);
                for (int j = 0; j < C; j++) begin
                    $write("%4d ", is_signed ? int'(hw_ppv_out[i][j]) : int'(unsigned'(hw_ppv_out[i][j])));
                    if (hw_ppv_out[i][j] !== exp_out[i][j]) ppv_err++;
                end
                if (i == trace_r)
                    $display("]   | TRACE PPV[%0d]: GOT=%4d (sat=%0b) --> [%s]",
                             trace_c,
                             is_signed ? int'(hw_ppv_out[trace_r][trace_c]) : int'(unsigned'(hw_ppv_out[trace_r][trace_c])),
                             hw_ppv_sat[trace_r][trace_c],
                             (hw_ppv_out[trace_r][trace_c] === exp_out[trace_r][trace_c]) ? "PASS" : "FAIL");
                else
                    $display("]");
            end

            // =================================================
            // SUB-BLOCK 4: PING-PONG SRAM & AXI4-STREAM EGRESS (Full 4x8 Matrix)
            // =================================================
            $display("\n  [SUB-BLOCK 4: u_ping_pong_out -> m_axis_tdata] Full 4x8 Egress (Left)   |   Horizontal Cell Trace Y[%0d][%0d] (Right)", trace_r, trace_c);
            for (int i = 0; i < R; i++) begin
                $write("    Row %0d EXP: [ ", i);
                for (int j = 0; j < C; j++)
                    $write("%4d ", is_signed ? int'(exp_out[i][j]) : int'(unsigned'(exp_out[i][j])));
                if (i == trace_r)
                    $display("]   | TRACE Egress[%0d][%0d]: EXP=%4d (m_axis_tdata=0x%016h)",
                             trace_r, trace_c,
                             is_signed ? int'(exp_out[trace_r][trace_c]) : int'(unsigned'(exp_out[trace_r][trace_c])),
                             rx_egress_beats[trace_r]);
                else
                    $display("]");

                $write("    Row %0d GOT: [ ", i);
                for (int j = 0; j < C; j++) begin
                    $write("%4d ", is_signed ? int'(got_egress[i][j]) : int'(unsigned'(got_egress[i][j])));
                    if (got_egress[i][j] !== exp_out[i][j] || hw_pp_sram[i][j] !== exp_out[i][j]) egress_err++;
                end
                if (i == trace_r)
                    $display("]   | TRACE Egress[%0d][%0d]: GOT=%4d (Byte[%0d]) --> [%s]",
                             trace_r, trace_c,
                             is_signed ? int'(got_egress[trace_r][trace_c]) : int'(unsigned'(got_egress[trace_r][trace_c])),
                             trace_c,
                             (got_egress[trace_r][trace_c] === exp_out[trace_r][trace_c]) ? "PASS" : "FAIL");
                else
                    $display("]");
            end

            total_mismatches = sa_err + ppv_err + egress_err;
            $display("\n  Sub-Block Mismatches -> Systolic Array: %0d | PPV: %0d | Ping-Pong/Egress: %0d",
                     sa_err, ppv_err, egress_err);
        end
    endtask

// ---------------------------------------------------------
// Reusable End-to-End Test Runner Task
// ---------------------------------------------------------
task automatic run_npu_test(
    input string              test_name,
    input int                 k_len,
    input logic [9:0]         a_base,
    input logic [9:0]         b_base,
    input logic [7:0]         bias_base,
    input logic               relu_en,
    input logic               leaky_en,
    input logic               is_signed,
    input logic signed [31:0] scale_mult,
    input logic [4:0]         scale_shift,
    input bit                 use_irq,
    input int                 in_bubble_cycles,
    input int                 out_stall_cycles,
    input bit                 test_busy_guard,
    input int                 trace_r,
    input int                 trace_c
);
    int local_errors;
    int data_mismatches;
    logic [31:0] status_val;
    begin
        local_errors = 0;
        @(posedge clk);
        mon_clear <= 1'b1;
        @(posedge clk);
        mon_clear <= 1'b0;

        $display("\n=========================================================================");
        $display(" RUNNING TEST: %s", test_name);
        $display(" Config: K=%0d | A_BASE=%0d, B_BASE=%0d, BIAS=%0d | InBubble=%0d, OutStall=%0d",
                 k_len, a_base, b_base, bias_base, in_bubble_cycles, out_stall_cycles);
        $display(" PPV   : relu=%0b, leaky=%0b, signed=%0b, mult=%0d, shift=%0d | IRQ=%0b",
                 relu_en, leaky_en, is_signed, scale_mult, scale_shift, use_irq);
        $display("=========================================================================");

        // 1. Compute Golden Reference across all stages
        for (int i = 0; i < R; i++) begin
            for (int j = 0; j < C; j++) begin
                automatic logic signed [31:0] sum = 32'sd0;
                for (int k = 0; k < k_len; k++)
                    sum += 32'(mat_a[i][k]) * 32'(mat_b[k][j]);
                exp_acc[i][j] = sum;
                exp_out[i][j] = golden_ppv(
                    sum, vec_bias[j], relu_en, leaky_en, is_signed,
                    scale_mult, scale_shift, exp_bias_add[i][j], exp_act[i][j]
                );
            end
        end

        // 2. DMA Ingress: Load Matrix A
        axil_write(ADDR_DMA_INGRESS, {14'd0, a_base, 6'd0, 2'b00});
        for (int k = 0; k < k_len; k++) begin
            automatic logic [63:0] beat_a = 64'd0;
            for (int i = 0; i < R; i++) beat_a[i*8 +: 8] = mat_a[i][k];
            sent_a_beats[k] = beat_a;
            axis_send_beat(beat_a, (k == k_len - 1), in_bubble_cycles);
        end

        // 3. DMA Ingress: Load Matrix B
        axil_write(ADDR_DMA_INGRESS, {14'd0, b_base, 6'd0, 2'b01});
        for (int k = 0; k < k_len; k++) begin
            automatic logic [63:0] beat_b = 64'd0;
            for (int j = 0; j < C; j++) beat_b[j*8 +: 8] = mat_b[k][j];
            sent_b_beats[k] = beat_b;
            axis_send_beat(beat_b, (k == k_len - 1), in_bubble_cycles);
        end

        // 4. DMA Ingress: Load Bias Vector (4 beats of 64-bit)
        axil_write(ADDR_DMA_INGRESS, {14'd0, 2'd0, bias_base, 6'd0, 2'b10});
        for (int b = 0; b < 4; b++) begin
            automatic logic [63:0] beat_bias;
            beat_bias = {vec_bias[b*2 + 1], vec_bias[b*2]};

            sent_bias_beats[b] = beat_bias;
            axis_send_beat(beat_bias, (b == 3), in_bubble_cycles);
        end

        // 5. Program Tile Descriptors & PPV Registers
        axil_write(ADDR_A_BASE,    {22'd0, a_base});
        axil_write(ADDR_B_BASE,    {22'd0, b_base});
        axil_write(ADDR_BIAS_ADDR, {24'd0, bias_base});
        axil_write(ADDR_K_LEN,     32'(k_len));
        axil_write(ADDR_PPV_CTRL,  {19'd0, scale_shift, 5'd0, is_signed, leaky_en, relu_en});
        axil_write(ADDR_PPV_SCALE, scale_mult);

        // 6. Launch Tile Execution
        axil_write(ADDR_CTRL, {29'd0, use_irq, 1'b0, 1'b1});

        // Optional: Verify launch-while-busy protection
        if (test_busy_guard) begin
            axil_read(ADDR_STATUS, status_val);
            if (status_val[0] == 1'b1) begin
                // Attempt spurious start while tile_busy == 1
                axil_write(ADDR_CTRL, {29'd0, use_irq, 1'b0, 1'b1});
                $display("  [PROTOCOL CHECK] Tested launch-while-busy guard while STATUS[0]=1");
            end
        end

        // 7. Wait for Completion & Ping-Pong Bank Ready
        if (use_irq) begin
            wait (irq_out == 1'b1);
            axil_read(ADDR_STATUS, status_val);
        end else begin
            do begin
                axil_read(ADDR_STATUS, status_val);
            end while (status_val[1] == 1'b0);

            if (irq_out !== 1'b0) begin
                $error("[%s] FAIL: irq_out asserted with irq_en=0!", test_name);
                local_errors++;
            end
        end

        while (status_val[2] == 1'b0) begin
            axil_read(ADDR_STATUS, status_val);
        end
        $display("  [%0t] u_csr STATUS = 0x%08h (busy=%0b, done=%0b, rd_bank_valid=%0b, sat=%0b)",
                 $time, status_val, status_val[0], status_val[1], status_val[2], status_val[3]);

        // Clear done_sticky (W1C)
        axil_write(ADDR_STATUS, 32'h0000_0002);

        // 8. Capture AXI4-Stream Master Egress Packet
        for (int r = 0; r < R; r++) begin
            if (out_stall_cycles > 0) begin
                m_axis_tready <= 1'b0;
                repeat (out_stall_cycles) @(posedge clk);
            end
            m_axis_tready <= 1'b1;
            do begin
                @(posedge clk);
            end while (!m_axis_tvalid);

            rx_egress_beats[r] = m_axis_tdata;
            if ((r == R - 1) && !m_axis_tlast) begin
                $error("[%s] FAIL: m_axis_tlast missing on final row %0d!", test_name, r);
                local_errors++;
            end else if ((r < R - 1) && m_axis_tlast) begin
                $error("[%s] FAIL: m_axis_tlast asserted early on row %0d!", test_name, r);
                local_errors++;
            end
        end
        m_axis_tready <= 1'b0;

        for (int i = 0; i < R; i++)
            for (int j = 0; j < C; j++)
                got_egress[i][j] = signed'(rx_egress_beats[i][j*8 +: 8]);

        // 9. Display End-to-End Trace & Verify All Sub-Blocks
        display_end_to_end_trace_and_verify(k_len, is_signed, trace_r, trace_c, data_mismatches);
        local_errors += data_mismatches;

        if (local_errors == 0) begin
            $display("  >>> RESULT [%s]: PASSED (0 mismatches)", test_name);
            tests_passed++;
        end else begin
            $display("  >>> RESULT [%s]: FAILED (%0d errors)", test_name, local_errors);
            tests_failed++;
        end
        repeat (4) @(posedge clk);
    end
endtask

// ---------------------------------------------------------
// Main Verification Stimulus Sequence (8 Comprehensive Tests)
// ---------------------------------------------------------
initial begin
    logic [31:0] rdata_tmp;
    rst_n          = 1'b0;
    mon_clear      = 1'b1;
    s_axil_awaddr  = '0;
    s_axil_awvalid = 1'b0;
    s_axil_wdata   = '0;
    s_axil_wstrb   = '0;
    s_axil_wvalid  = 1'b0;
    s_axil_bready  = 1'b0;
    s_axil_araddr  = '0;
    s_axil_arvalid = 1'b0;
    s_axil_rready  = 1'b0;
    s_axis_tdata   = '0;
    s_axis_tvalid  = 1'b0;
    s_axis_tlast   = 1'b0;
    m_axis_tready  = 1'b0;

    repeat (5) @(posedge clk);
    rst_n     = 1'b1;
    mon_clear = 1'b0;
    repeat (2) @(posedge clk);

    // =====================================================
    // PRE-CHECK: AXI4-Lite Unmapped Read & WSTRB Masking
    // =====================================================
    $display("\n=========================================================================");
    $display(" PRE-CHECK: AXI4-Lite Protocol (Unmapped Read & WSTRB Byte Masking)");
    $display("=========================================================================");
    axil_read(6'h3C, rdata_tmp);
    if (rdata_tmp !== 32'hDEAD_BEEF) begin
        $error("FAIL: Unmapped AXI4-Lite read returned 0x%08h (expected 0xDEAD_BEEF)", rdata_tmp);
        tests_failed++;
    end else begin
        $display("  [PASS] Unmapped address 0x3C returned 0x%08h", rdata_tmp);
        tests_passed++;
    end

    axil_write(ADDR_PPV_SCALE, 32'h1122_3344);
    axil_write_strb(ADDR_PPV_SCALE, 32'hAABB_CCDD, 4'b0101); // Update only bytes 0 and 2
    axil_read(ADDR_PPV_SCALE, rdata_tmp);
    if (rdata_tmp !== 32'h11BB_33DD) begin
        $error("FAIL: WSTRB masking returned 0x%08h (expected 0x11BB_33DD)", rdata_tmp);
        tests_failed++;
    end else begin
        $display("  [PASS] WSTRB=4'b0101 masked write returned 0x%08h", rdata_tmp);
        tests_passed++;
    end

    // =====================================================
    // TC1: Standard Signed GEMM + ReLU + IRQ (Trace Y[1][3])
    // =====================================================
    for (int i = 0; i < R; i++)
        for (int k = 0; k < 6; k++)
            mat_a[i][k] = 8'((i + 1) * 3 - (k * 2));
    for (int k = 0; k < 6; k++)
        for (int j = 0; j < C; j++)
            mat_b[k][j] = 8'((j + 1) - (k % 3) * 2);
    for (int j = 0; j < C; j++)
        vec_bias[j] = 32'((j - 2) * 10);

    run_npu_test(
        .test_name("TC1: Standard Signed GEMM + ReLU (K=6)"),
        .k_len(6), .a_base(10'd0), .b_base(10'd0), .bias_base(8'd0),
        .relu_en(1'b1), .leaky_en(1'b0), .is_signed(1'b1),
        .scale_mult(32'sd3), .scale_shift(5'd2), .use_irq(1'b1),
        .in_bubble_cycles(0), .out_stall_cycles(1), .test_busy_guard(1'b0),
        .trace_r(1), .trace_c(3)
    );

    // =====================================================
    // TC2: Minimum K=1 & Polling Mode (Trace Y[2][0])
    // =====================================================
    mat_a[0][0] =  8'sd10; mat_a[1][0] = -8'sd20;
    mat_a[2][0] =  8'sd35; mat_a[3][0] = -8'sd5;
    for (int j = 0; j < C; j++) begin
        mat_b[0][j] = (j % 2 == 0) ? 8'sd4 : -8'sd3;
        vec_bias[j] = 32'sd15;
    end

    run_npu_test(
        .test_name("TC2: Corner Case Minimum Accumulation (K=1, Polling)"),
        .k_len(1), .a_base(10'd0), .b_base(10'd0), .bias_base(8'd0),
        .relu_en(1'b1), .leaky_en(1'b0), .is_signed(1'b1),
        .scale_mult(32'sd1), .scale_shift(5'd0), .use_irq(1'b0),
        .in_bubble_cycles(0), .out_stall_cycles(0), .test_busy_guard(1'b0),
        .trace_r(2), .trace_c(0)
    );

    // =====================================================
    // TC3: Signed Saturation [+127 / -128] (Trace Y[0][5])
    // =====================================================
    for (int i = 0; i < R; i++)
        for (int k = 0; k < 4; k++)
            mat_a[i][k] = (i < 2) ? 8'sd127 : -8'sd128;
    for (int k = 0; k < 4; k++)
        for (int j = 0; j < C; j++)
            mat_b[k][j] = (j < 4) ? 8'sd127 : -8'sd128;
    for (int j = 0; j < C; j++)
        vec_bias[j] = (j % 2 == 0) ? 32'sd500 : -32'sd500;

    run_npu_test(
        .test_name("TC3: Corner Case Signed Saturation [+127 / -128]"),
        .k_len(4), .a_base(10'd0), .b_base(10'd0), .bias_base(8'd0),
        .relu_en(1'b0), .leaky_en(1'b0), .is_signed(1'b1),
        .scale_mult(32'sd10), .scale_shift(5'd4), .use_irq(1'b1),
        .in_bubble_cycles(0), .out_stall_cycles(0), .test_busy_guard(1'b0),
        .trace_r(0), .trace_c(5)
    );

    // =====================================================
    // TC4: Leaky ReLU (>>> 2) (Trace Y[3][7])
    // =====================================================
    for (int i = 0; i < R; i++)
        for (int k = 0; k < 3; k++)
            mat_a[i][k] = -8'((i + 2) * 4);
    for (int k = 0; k < 3; k++)
        for (int j = 0; j < C; j++)
            mat_b[k][j] = 8'(j + 1);
    for (int j = 0; j < C; j++)
        vec_bias[j] = -32'sd16;

    run_npu_test(
        .test_name("TC4: Corner Case Leaky ReLU (>>> 2)"),
        .k_len(3), .a_base(10'd0), .b_base(10'd0), .bias_base(8'd0),
        .relu_en(1'b1), .leaky_en(1'b1), .is_signed(1'b1),
        .scale_mult(32'sd1), .scale_shift(5'd0), .use_irq(1'b1),
        .in_bubble_cycles(0), .out_stall_cycles(0), .test_busy_guard(1'b0),
        .trace_r(3), .trace_c(7)
    );

    // =====================================================
    // TC5: Unsigned Output [0..255] (Trace Y[0][1])
    // =====================================================
    for (int i = 0; i < R; i++)
        for (int k = 0; k < 4; k++)
            mat_a[i][k] = (i == 3) ? -8'sd40 : 8'((i + 1) * 15);
    for (int k = 0; k < 4; k++)
        for (int j = 0; j < C; j++)
            mat_b[k][j] = 8'(j + 2);
    for (int j = 0; j < C; j++)
        vec_bias[j] = 32'sd20;

    run_npu_test(
        .test_name("TC5: Corner Case Unsigned Clamping [0..255]"),
        .k_len(4), .a_base(10'd0), .b_base(10'd0), .bias_base(8'd0),
        .relu_en(1'b0), .leaky_en(1'b0), .is_signed(1'b0),
        .scale_mult(32'sd1), .scale_shift(5'd0), .use_irq(1'b1),
        .in_bubble_cycles(0), .out_stall_cycles(0), .test_busy_guard(1'b0),
        .trace_r(0), .trace_c(1)
    );


    // =====================================================
    // TC6: Non-Zero SRAM Offsets + Busy Guard + Stream Bubbles/Stalls
    // =====================================================
    for (int i = 0; i < R; i++)
        for (int k = 0; k < 8; k++)
            mat_a[i][k] = 8'((i - 1) * 5 + (k - 3));
    for (int k = 0; k < 8; k++)
        for (int j = 0; j < C; j++)
            mat_b[k][j] = 8'((k - 4) * (j % 3 - 1));
    for (int j = 0; j < C; j++)
        vec_bias[j] = 32'(j * 5 - 15);

    run_npu_test(
        .test_name("TC6: Non-Zero Offsets + Busy Guard + Ingress Bubbles + Egress Stalls"),
        .k_len(8), .a_base(10'd32), .b_base(10'd64), .bias_base(8'd8),
        .relu_en(1'b1), .leaky_en(1'b0), .is_signed(1'b1),
        .scale_mult(32'sd5), .scale_shift(5'd3), .use_irq(1'b1),
        .in_bubble_cycles(2), .out_stall_cycles(4), .test_busy_guard(1'b1),
        .trace_r(2), .trace_c(5)
    );

    // =====================================================
    // TC7: Soft Clear Reset Recovery (CTRL[1] = 1)
    // =====================================================
    $display("\n=========================================================================");
    $display(" RUNNING TEST: TC7: Soft Clear Reset Recovery (CTRL[1]=1)");
    $display("=========================================================================");
    axil_write(ADDR_CTRL, 32'h0000_0002); // Pulse soft_clear
    repeat (2) @(posedge clk);
    axil_read(ADDR_STATUS, rdata_tmp);
    if (rdata_tmp[2:0] !== 3'b000) begin
        $error("FAIL: soft_clear left dirty status 0x%08h", rdata_tmp);
        tests_failed++;
    end else begin
        $display("  [PASS] soft_clear cleanly reset tile & ping-pong state (STATUS=0x%08h)", rdata_tmp);
        tests_passed++;
    end
  
    // =====================================================
    // TC8: Overlapped Dual-Bank Ping-Pong + Full Backpressure
    // =====================================================
    begin : tc8_block
        logic signed [7:0]  tileA_a[0:R-1][0:3], tileA_b[0:3][0:C-1];
        logic signed [31:0] tileA_bias[0:C-1];
        logic signed [7:0]  tileA_exp[0:R-1][0:C-1], tileA_got[0:R-1][0:C-1];

        logic signed [7:0]  tileB_a[0:R-1][0:3], tileB_b[0:3][0:C-1];
        logic signed [31:0] tileB_bias[0:C-1];
        logic signed [7:0]  tileB_exp[0:R-1][0:C-1], tileB_got[0:R-1][0:C-1];

        logic signed [31:0] dummy_b, dummy_act;
        logic [63:0]        rx_a[0:R-1], rx_b[0:R-1];
        logic [31:0]        st_val;
        automatic int       tc8_err = 0;


            $display("\n=========================================================================");
            $display(" RUNNING TEST: TC8: Overlapped Dual-Bank Ping-Pong & Egress Backpressure");
            $display("=========================================================================");

            // Reset ping-pong pointers cleanly before dual-tile test
            axil_write(ADDR_CTRL, 32'h0000_0002);
            repeat (2) @(posedge clk);

            // Prepare distinct data for Tile A (stored at offset 0) and Tile B (stored at offset 16)
            for (int i = 0; i < R; i++) begin
                for (int k = 0; k < 4; k++) begin
                    tileA_a[i][k] = 8'(i + k + 2);
                    tileB_a[i][k] = 8'((i + 1) * 4 - k);
                end
            end
            for (int k = 0; k < 4; k++) begin
                for (int j = 0; j < C; j++) begin
                    tileA_b[k][j] = 8'(j + 1);
                    tileB_b[k][j] = 8'((j % 4) + 2);
                end
            end
            for (int j = 0; j < C; j++) begin
                tileA_bias[j] = 32'sd10;
                tileB_bias[j] = 32'sd25;
            end

            // Compute Golden Outputs for Tile A & Tile B
            for (int i = 0; i < R; i++) begin
                for (int j = 0; j < C; j++) begin
                    automatic logic signed [31:0] sumA = 0, sumB = 0;
                    for (int k = 0; k < 4; k++) begin
                        sumA += 32'(tileA_a[i][k]) * 32'(tileA_b[k][j]);
                        sumB += 32'(tileB_a[i][k]) * 32'(tileB_b[k][j]);
                    end
                    tileA_exp[i][j] = golden_ppv(sumA, tileA_bias[j], 1'b1, 1'b0, 1'b1, 32'sd1, 5'd0, dummy_b, dummy_act);
                    tileB_exp[i][j] = golden_ppv(sumB, tileB_bias[j], 1'b1, 1'b0, 1'b1, 32'sd1, 5'd0, dummy_b, dummy_act);
                end
            end

            // 1. Pre-load BOTH Tile A (addr 0) and Tile B (addr 16) into Front-End SRAMs
            axil_write(ADDR_DMA_INGRESS, {14'd0, 10'd0, 6'd0, 2'b00});
            for (int k = 0; k < 4; k++) begin
                automatic logic [63:0] b_a = 64'd0;
                for (int i = 0; i < R; i++) b_a[i*8 +: 8] = tileA_a[i][k];
                axis_send_beat(b_a, (k == 3), 0);
            end
            axil_write(ADDR_DMA_INGRESS, {14'd0, 10'd0, 6'd0, 2'b01});
            for (int k = 0; k < 4; k++) begin
                automatic logic [63:0] b_b = 64'd0;
                for (int j = 0; j < C; j++) b_b[j*8 +: 8] = tileA_b[k][j];
                axis_send_beat(b_b, (k == 3), 0);
            end
            axil_write(ADDR_DMA_INGRESS, {14'd0, 2'd0, 8'd0, 6'd0, 2'b10});
            for (int b = 0; b < 4; b++)
                axis_send_beat({tileA_bias[b*2+1], tileA_bias[b*2]}, (b == 3), 0);

            axil_write(ADDR_DMA_INGRESS, {14'd0, 10'd16, 6'd0, 2'b00});
            for (int k = 0; k < 4; k++) begin
                automatic logic [63:0] b_a = 64'd0;
                for (int i = 0; i < R; i++) b_a[i*8 +: 8] = tileB_a[i][k];
                axis_send_beat(b_a, (k == 3), 0);
            end
            axil_write(ADDR_DMA_INGRESS, {14'd0, 10'd16, 6'd0, 2'b01});
            for (int k = 0; k < 4; k++) begin
                automatic logic [63:0] b_b = 64'd0;
                for (int j = 0; j < C; j++) b_b[j*8 +: 8] = tileB_b[k][j];
                axis_send_beat(b_b, (k == 3), 0);
            end
            axil_write(ADDR_DMA_INGRESS, {14'd0, 2'd0, 8'd4, 6'd0, 2'b10});
            for (int b = 0; b < 4; b++)
                axis_send_beat({tileB_bias[b*2+1], tileB_bias[b*2]}, (b == 3), 0);

            // 2. Launch Tile A with m_axis_tready = 0 (Stalls Bank 0 on egress!)
            m_axis_tready <= 1'b0;
            axil_write(ADDR_A_BASE,    32'd0);
            axil_write(ADDR_B_BASE,    32'd0);
            axil_write(ADDR_BIAS_ADDR, 32'd0);
            axil_write(ADDR_K_LEN,     32'd4);
            axil_write(ADDR_PPV_CTRL,  32'h0000_0005); // relu=1, is_signed=1, shift=0
            axil_write(ADDR_PPV_SCALE, 32'sd1);
            axil_write(ADDR_CTRL,      32'h0000_0001); // Start Tile A

            // Wait until Tile A finishes & locks Bank 0
            do begin
                axil_read(ADDR_STATUS, st_val);
            end while (st_val[2] == 1'b0);
            axil_write(ADDR_STATUS, 32'h0000_0002); // Clear done_sticky
            $display("  [%0t] Tile A committed to Bank 0 (m_axis_tready=0 holding Bank 0 full)", $time);

            // 3. Immediately Launch Tile B into Bank 1 while Bank 0 is still stalled!
            axil_write(ADDR_A_BASE,    32'd16);
            axil_write(ADDR_B_BASE,    32'd16);
            axil_write(ADDR_BIAS_ADDR, 32'd4);
            axil_write(ADDR_CTRL,      32'h0000_0001); // Start Tile B

            // Wait for Tile B to finish writing into Bank 1 (both banks now full!)
            do begin
                axil_read(ADDR_STATUS, st_val);
            end while (st_val[1] == 1'b0);
            repeat (6) @(posedge clk);
            axil_write(ADDR_STATUS, 32'h0000_0002);
            $display("  [%0t] Tile B committed to Bank 1 (Both Ping-Pong Banks Full, ppv_ready=%0b)",
                     $time, dut.u_tile.u_ping_pong_out.ppv_ready);

            // 4. Unstall Egress (m_axis_tready = 1) and Drain BOTH Tile A and Tile B Packets
            for (int r = 0; r < R; r++) begin
                m_axis_tready <= 1'b1;
                do begin
                    @(posedge clk);
                end while (!m_axis_tvalid);
                rx_a[r] = m_axis_tdata;
                if ((r == R - 1) && !m_axis_tlast) begin
                    $error("[TC8] FAIL: Tile A missing m_axis_tlast on row %0d", r);
                    tc8_err++;
                end
            end

            for (int r = 0; r < R; r++) begin
                m_axis_tready <= 1'b1;
                do begin
                    @(posedge clk);
                end while (!m_axis_tvalid);
                rx_b[r] = m_axis_tdata;
                if ((r == R - 1) && !m_axis_tlast) begin
                    $error("[TC8] FAIL: Tile B missing m_axis_tlast on row %0d", r);
                    tc8_err++;
                end
            end
            m_axis_tready <= 1'b0;

            // 5. Compare Tile A and Tile B Outputs
            for (int i = 0; i < R; i++) begin
                for (int j = 0; j < C; j++) begin
                    tileA_got[i][j] = signed'(rx_a[i][j*8 +: 8]);
                    tileB_got[i][j] = signed'(rx_b[i][j*8 +: 8]);
                    if (tileA_got[i][j] !== tileA_exp[i][j]) tc8_err++;
                    if (tileB_got[i][j] !== tileB_exp[i][j]) tc8_err++;
                end
            end

            $display("  [TILE A EGRESS CHECK]");
            for (int i = 0; i < R; i++) begin
                $write("    Row %0d EXP: [ ", i);
                for (int j = 0; j < C; j++) $write("%4d ", tileA_exp[i][j]);
                $write("] | GOT: [ ");
                for (int j = 0; j < C; j++) $write("%4d ", tileA_got[i][j]);
                $display("]");
            end

            $display("  [TILE B EGRESS CHECK]");
            for (int i = 0; i < R; i++) begin
                $write("    Row %0d EXP: [ ", i);
                for (int j = 0; j < C; j++) $write("%4d ", tileB_exp[i][j]);
                $write("] | GOT: [ ");
                for (int j = 0; j < C; j++) $write("%4d ", tileB_got[i][j]);
                $display("]");
            end

            if (tc8_err == 0) begin
                $display("  >>> RESULT [TC8: Overlapped Dual-Bank Ping-Pong]: PASSED (0 mismatches)");
                tests_passed++;
            end else begin
                $display("  >>> RESULT [TC8: Overlapped Dual-Bank Ping-Pong]: FAILED (%0d errors)", tc8_err);
                tests_failed++;
            end
        end
     // =====================================================
     // TC9: Medium-Deep K=16 (A: 4x16, B: 16x8 -> Y: 4x8)
     // =====================================================
     for (int i = 0; i < R; i++)
         for (int k = 0; k < 16; k++)
             mat_a[i][k] = 8'(((i + 1) * (k + 2)) % 15 - 7);
     for (int k = 0; k < 16; k++)
         for (int j = 0; j < C; j++)
             mat_b[k][j] = 8'(((k + j) % 13) - 6);
     for (int j = 0; j < C; j++)
         vec_bias[j] = 32'(j * 12 - 30);

     run_npu_test(
         .test_name("TC9: Medium-Deep Reduction (A:4x16 x B:16x8)"),
         .k_len(16), .a_base(10'd0), .b_base(10'd0), .bias_base(8'd0),
         .relu_en(1'b1), .leaky_en(1'b0), .is_signed(1'b1),
         .scale_mult(32'sd3), .scale_shift(5'd4), .use_irq(1'b1),
         .in_bubble_cycles(0), .out_stall_cycles(0), .test_busy_guard(1'b0),
         .trace_r(2), .trace_c(4)
     );

     // =====================================================
     // TC10: Deep K=32 (A: 4x32, B: 32x8 -> Y: 4x8)
     // =====================================================
     for (int i = 0; i < R; i++)
         for (int k = 0; k < 32; k++)
             mat_a[i][k] = 8'(((i * 3 + k) % 19) - 9);
     for (int k = 0; k < 32; k++)
         for (int j = 0; j < C; j++)
             mat_b[k][j] = 8'(((k * 2 - j) % 17) - 8);
     for (int j = 0; j < C; j++)
         vec_bias[j] = 32'(25 - j * 8);

     run_npu_test(
         .test_name("TC10: Deep Reduction (A:4x32 x B:32x8)"),
         .k_len(32), .a_base(10'd0), .b_base(10'd0), .bias_base(8'd0),
         .relu_en(1'b1), .leaky_en(1'b0), .is_signed(1'b1),
         .scale_mult(32'sd5), .scale_shift(5'd5), .use_irq(1'b1),
         .in_bubble_cycles(0), .out_stall_cycles(1), .test_busy_guard(1'b0),
         .trace_r(1), .trace_c(6)
     );

     // =====================================================
     // TC11: Very Deep K=128 Stress Test (A: 4x128, B: 128x8 -> Y: 4x8)
     // =====================================================
     for (int i = 0; i < R; i++)
         for (int k = 0; k < 128; k++)
             mat_a[i][k] = 8'(((i + k) % 11) - 5);
     for (int k = 0; k < 128; k++)
         for (int j = 0; j < C; j++)
             mat_b[k][j] = 8'(((k + j * 3) % 11) - 5);
     for (int j = 0; j < C; j++)
         vec_bias[j] = 32'(j * 20 - 50);

     run_npu_test(
         .test_name("TC11: Stress Deep Reduction (A:4x128 x B:128x8)"),
         .k_len(128), .a_base(10'd100), .b_base(10'd200), .bias_base(8'd16),
         .relu_en(1'b1), .leaky_en(1'b0), .is_signed(1'b1),
         .scale_mult(32'sd3), .scale_shift(5'd6), .use_irq(1'b1),
         .in_bubble_cycles(0), .out_stall_cycles(0), .test_busy_guard(1'b0),
         .trace_r(3), .trace_c(2)
     );
        // =====================================================
        // TC12: Full-Depth K=256 (A: 4x256, B: 256x8 -> Y: 4x8)
        // =====================================================
        for (int i = 0; i < R; i++)
            for (int k = 0; k < 256; k++)
                mat_a[i][k] = 8'(((i * 5 + k) % 15) - 7);
        for (int k = 0; k < 256; k++)
            for (int j = 0; j < C; j++)
                mat_b[k][j] = 8'(((k * 3 - j * 2) % 15) - 7);
        for (int j = 0; j < C; j++)
            vec_bias[j] = 32'((j - 4) * 25);

        run_npu_test(
            .test_name("TC12: Large Depth Reduction (A:4x256 x B:256x8)"),
            .k_len(256), .a_base(10'd512), .b_base(10'd512), .bias_base(8'd32),
            .relu_en(1'b1), .leaky_en(1'b0), .is_signed(1'b1),
            .scale_mult(32'sd3), .scale_shift(5'd7), .use_irq(1'b1),
            .in_bubble_cycles(0), .out_stall_cycles(0), .test_busy_guard(1'b0),
            .trace_r(2), .trace_c(6)
        );

// =====================================================
// Final Summary Report
// =====================================================
$display("\n=========================================================================");
$display(" FINAL REGRESSION SUMMARY");
$display("-------------------------------------------------------------------------");
$display("   TOTAL CHECKS : %0d", tests_passed + tests_failed);
$display("   PASSED       : %0d", tests_passed);
$display("   FAILED       : %0d", tests_failed);
$display("=========================================================================");
if (tests_failed > 0)
$fatal(1, "REGRESSION FAILED!");
else
$finish;
end
// Watchdog Timeout
initial begin
#300000;
$fatal(1, "TIMEOUT: Simulation hung!");
end
endmodule
