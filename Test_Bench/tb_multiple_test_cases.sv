`timescale 1ns / 1ps

module tb_tiny_npu_top_multiple_test_cases;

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
    localparam int MAX_K       = 16;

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
    // DUT Signals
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
    // Test Stimulus & Golden Reference Buffers
    // ---------------------------------------------------------
    logic signed [7:0]  mat_a     [0:R-1][0:MAX_K-1];
    logic signed [7:0]  mat_b     [0:MAX_K-1][0:C-1];
    logic signed [31:0] vec_bias  [0:C-1];
    logic signed [31:0] exp_acc   [0:R-1][0:C-1];
    logic signed [31:0] exp_act   [0:R-1][0:C-1];
    logic signed [7:0]  exp_out   [0:R-1][0:C-1];
    logic signed [7:0]  got_egress[0:R-1][0:C-1];

    // ---------------------------------------------------------
    // Hardware Sub-Block Capture Buffers (Snoopers)
    // ---------------------------------------------------------
    bit                 mon_clear;
    int                 sram_a_beats, sram_b_beats, sram_bias_beats;
    logic signed [7:0]  hw_sram_a    [0:MAX_K-1][0:R-1];
    logic signed [7:0]  hw_sram_b    [0:MAX_K-1][0:C-1];
    logic signed [31:0] hw_sram_bias [0:C-1];

    int                 sa_drain_row_cnt;
    logic signed [31:0] hw_sa_acc    [0:R-1][0:C-1];

    int                 ppv_out_row_cnt;
    logic signed [7:0]  hw_ppv_out   [0:R-1][0:C-1];
    logic               hw_ppv_sat   [0:R-1][0:C-1];

    int                 pp_wr_row_cnt;
    logic signed [7:0]  hw_pp_sram   [0:R-1][0:C-1];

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
            a_rd_en_d       <= 1'b0;
            b_rd_en_d       <= 1'b0;
            bias_rd_en_d    <= 1'b0;
            sram_a_beats    <= 0;
            sram_b_beats    <= 0;
            sram_bias_beats <= 0;
            sa_drain_row_cnt<= 0;
            ppv_out_row_cnt <= 0;
            pp_wr_row_cnt   <= 0;
        end else begin
            // 1-cycle latency tracking for Front-End SRAM reads
            a_rd_en_d    <= dut.u_tile.u_frontend_srams.a_rd_en;
            b_rd_en_d    <= dut.u_tile.u_frontend_srams.b_rd_en;
            bias_rd_en_d <= dut.u_tile.u_frontend_srams.bias_rd_en;

            // Capture u_frontend_srams outputs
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

            // Capture u_systolic_array drained outputs (Bottom row exits first: R-1 down to 0)
            if (dut.u_tile.u_systolic_array.acc_result_valid_out[0] && sa_drain_row_cnt < R) begin
                int target_row;
                target_row = (R - 1) - sa_drain_row_cnt;
                for (int j = 0; j < C; j++) begin
                    hw_sa_acc[target_row][j] <= dut.u_tile.u_systolic_array.acc_result_out[j];
                end
                sa_drain_row_cnt <= sa_drain_row_cnt + 1;
            end

            // Capture u_post_proc_vec outputs (Bottom row exits first: R-1 down to 0)
            if (dut.u_tile.u_post_proc_vec.valid_out && ppv_out_row_cnt < R) begin
                int target_row;
                target_row = (R - 1) - ppv_out_row_cnt;
                for (int j = 0; j < C; j++) begin
                    hw_ppv_out[target_row][j] <= signed'(dut.u_tile.u_post_proc_vec.data_out[j]);
                    hw_ppv_sat[target_row][j] <= dut.u_tile.u_post_proc_vec.sat_flag[j];
                end
                ppv_out_row_cnt <= ppv_out_row_cnt + 1;
            end

            // Capture u_ping_pong_out write port
            if (dut.u_tile.u_ping_pong_out.ppv_valid_in && dut.u_tile.u_ping_pong_out.ppv_ready && pp_wr_row_cnt < R) begin
                int target_row;
                target_row = (R - 1) - pp_wr_row_cnt;
                for (int j = 0; j < C; j++) begin
                    hw_pp_sram[target_row][j] <= signed'(dut.u_tile.u_ping_pong_out.ppv_data_in[j*8 +: 8]);
                end
                pp_wr_row_cnt <= pp_wr_row_cnt + 1;

                // ---> PASTE THE DEBUG DISPLAY HERE <---
                $display("  [DEBUG PP_SRAM WRITE] time=%0t | wr_bank=%0b | wr_row_ptr=%0d | data=0x%016h",
                         $time,
                         dut.u_tile.u_ping_pong_out.wr_bank,
                         dut.u_tile.u_ping_pong_out.wr_row_ptr,
                         dut.u_tile.u_ping_pong_out.ppv_data_in);
            end

        end
    end

    // ---------------------------------------------------------
    // AXI4-Lite Bus Functional Tasks
    // ---------------------------------------------------------
    task automatic axil_write(input logic [AXI_ADDR_W-1:0] addr, input logic [31:0] data);
        begin
            @(posedge clk);
            s_axil_awaddr  <= addr;
            s_axil_awvalid <= 1'b1;
            s_axil_wdata   <= data;
            s_axil_wstrb   <= 4'hF;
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
// AXI4-Stream Ingress Task (Single 64-bit Beat)
// ---------------------------------------------------------
task automatic axis_send_beat(input logic [63:0] data, input logic last);
    begin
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
// Golden Reference Helper (Matches post_proc_vector)
// ---------------------------------------------------------
function automatic logic signed [7:0] golden_ppv(
    input  logic signed [31:0] acc,
    input  logic signed [31:0] bias,
    input  logic               relu_en,
    input  logic               leaky_en,
    input  logic               is_signed,
    input  logic signed [31:0] scale_mult,
    input  logic [4:0]         scale_shift,
    output logic signed [31:0] act_debug
);
    logic signed [31:0] biased;
    logic signed [31:0] activated;
    logic signed [63:0] prod;
    logic signed [63:0] shifted;
    logic signed [7:0]  clamped;
    begin
        biased = acc + bias;
        if (relu_en) begin
            if (biased < 32'sd0)
                activated = leaky_en ? (biased >>> 2) : 32'sd0;
            else
                activated = biased;
        end else begin
            activated = biased;
        end
        act_debug = activated;

        prod = 64'(activated) * 64'(scale_mult);
        if (scale_shift > 5'd0)
            shifted = (prod + (64'sd1 <<< (scale_shift - 5'd1))) >>> scale_shift;
        else
            shifted = prod;

            if (is_signed) begin
                prod = 64'(activated) * 64'(scale_mult);
                if (scale_shift > 5'd0)
                    shifted = (prod + (64'sd1 <<< (scale_shift - 5'd1))) >>> scale_shift;
                else
                    shifted = prod;

                if (shifted > 64'sd127)
                    clamped = 8'sd127;
                else if (shifted < -64'sd128)
                    clamped = -8'sd128;
                else
                    clamped = shifted[7:0];
            end else begin
                // Matches RTL spec: zero-extend 32-bit value as unsigned UINT32
                logic [63:0] u_prod, u_shifted;
                u_prod = {32'd0, activated} * 64'(unsigned'(scale_mult));
                if (scale_shift > 5'd0)
                    u_shifted = (u_prod + (64'd1 << (scale_shift - 5'd1))) >> scale_shift;
                else
                    u_shifted = u_prod;

                if (u_shifted > 64'd255)
                    clamped = 8'hFF;
                else
                    clamped = u_shifted[7:0];
            end

        return clamped;
    end
endfunction

// ---------------------------------------------------------
// Sub-Block Display & Expected vs. Actual Comparison Task
// ---------------------------------------------------------
task automatic display_and_verify_all_blocks(
    input  int k_len,
    input  bit is_signed,
    output int total_mismatches
);
    int sa_err, ppv_err, egress_err;
    begin
        total_mismatches = 0;
        sa_err           = 0;
        ppv_err          = 0;
        egress_err       = 0;

        // -------------------------------------------------
        // SUB-BLOCK 1: u_dma_shim -> u_frontend_srams
        // -------------------------------------------------
        $display("  [SUB-BLOCK 1: u_frontend_srams] Actual RTL Read Outputs (A_vec, B_vec, Bias_vec):");
        $display("    -> Matrix A Read Out (%0d beats captured):", sram_a_beats);
        for (int k = 0; k < k_len; k++) begin
            $write("       k=%0d : [ ", k);
            for (int i = 0; i < R; i++) $write("%4d ", hw_sram_a[k][i]);
            $display("]");
        end

        $display("    -> Matrix B Read Out (%0d beats captured):", sram_b_beats);
        for (int k = 0; k < k_len; k++) begin
            $write("       k=%0d : [ ", k);
            for (int j = 0; j < C; j++) $write("%4d ", hw_sram_b[k][j]);
            $display("]");
        end

        $write("    -> Bias Vector Read Out: [ ");
        for (int j = 0; j < C; j++) $write("%6d ", hw_sram_bias[j]);
        $display("]");

        // -------------------------------------------------
        // SUB-BLOCK 2: u_systolic_array (Expected vs Actual RTL)
        // -------------------------------------------------
        $display("\n  [SUB-BLOCK 2: u_systolic_array] INT32 Accumulators (Expected vs. Actual RTL):");
        for (int i = 0; i < R; i++) begin
            $write("    Row %0d EXP: [ ", i);
            for (int j = 0; j < C; j++) $write("%7d ", exp_acc[i][j]);
            $display("]");

            $write("    Row %0d GOT: [ ", i);
            for (int j = 0; j < C; j++) $write("%7d ", hw_sa_acc[i][j]);
            $display("]");

            $write("    Row %0d CMP: [ ", i);
            for (int j = 0; j < C; j++) begin
                if (hw_sa_acc[i][j] === exp_acc[i][j]) $write("     OK ");
                else begin
                    $write("    ERR ");
                    sa_err++;
                end
            end
            $display("]");
        end

        // -------------------------------------------------
        // SUB-BLOCK 3: u_post_proc_vec (Expected vs Actual RTL)
        // -------------------------------------------------
        $display("\n  [SUB-BLOCK 3: u_post_proc_vec] Quantized Output + Sat Flags (Expected vs. Actual RTL):");
        for (int i = 0; i < R; i++) begin
            $write("    Row %0d EXP: [ ", i);
            for (int j = 0; j < C; j++) begin
                if (is_signed) $write("%4d ", exp_out[i][j]);
                else           $write("%4d ", unsigned'(exp_out[i][j]));
            end
            $display("]");

            $write("    Row %0d GOT: [ ", i);
            for (int j = 0; j < C; j++) begin
                if (is_signed) $write("%4d ", hw_ppv_out[i][j]);
                else           $write("%4d ", unsigned'(hw_ppv_out[i][j]));
            end
            $display("]");

            $write("    Row %0d SAT: [ ", i);
            for (int j = 0; j < C; j++) $write("   %0b ", hw_ppv_sat[i][j]);
            $display("]");

            $write("    Row %0d CMP: [ ", i);
            for (int j = 0; j < C; j++) begin
                if (hw_ppv_out[i][j] === exp_out[i][j]) $write("  OK ");
                else begin
                    $write(" ERR ");
                    ppv_err++;
                end
            end
            $display("]");
        end

        // -------------------------------------------------
        // SUB-BLOCK 4: u_ping_pong_out -> u_dma_shim (Egress)
        // -------------------------------------------------
        $display("\n  [SUB-BLOCK 4: u_ping_pong_out & u_dma_shim] Final AXI4-Stream Egress (Expected vs. Received):");
        for (int i = 0; i < R; i++) begin
            $write("    Row %0d EXP: [ ", i);
            for (int j = 0; j < C; j++) begin
                if (is_signed) $write("%4d ", exp_out[i][j]);
                else           $write("%4d ", unsigned'(exp_out[i][j]));
            end
            $display("]");

            $write("    Row %0d GOT: [ ", i);
            for (int j = 0; j < C; j++) begin
                if (is_signed) $write("%4d ", got_egress[i][j]);
                else           $write("%4d ", unsigned'(got_egress[i][j]));
            end
            $display("]");

            $write("    Row %0d CMP: [ ", i);
            for (int j = 0; j < C; j++) begin
                if (got_egress[i][j] === exp_out[i][j] && hw_pp_sram[i][j] === exp_out[i][j]) $write("  OK ");
                else begin
                    $write(" ERR ");
                    egress_err++;
                end
            end
            $display("]");
        end

        $display("\n  Summary of Sub-Block Mismatches -> Systolic Array: %0d | PPV: %0d | Ping-Pong/Egress: %0d",
                 sa_err, ppv_err, egress_err);
        total_mismatches = sa_err + ppv_err + egress_err;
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
    input int                 stall_cycles
);
    int local_errors;
    int data_mismatches;
    logic [31:0] status_val;
    logic [63:0] rx_rows [0:R-1];
    begin
        local_errors = 0;

        // Reset sub-block capture counters before test starts
        @(posedge clk);
        mon_clear <= 1'b1;
        @(posedge clk);
        mon_clear <= 1'b0;

        $display("\n====================================================================");
        $display(" RUNNING TEST: %s", test_name);
        $display(" Config: K=%0d | A_BASE=%0d, B_BASE=%0d, BIAS_ADDR=%0d", k_len, a_base, b_base, bias_base);
        $display(" PPV   : relu=%0b, leaky=%0b, signed=%0b, mult=%0d, shift=%0d | IRQ=%0b, Stall=%0d",
                 relu_en, leaky_en, is_signed, scale_mult, scale_shift, use_irq, stall_cycles);
        $display("====================================================================");

        // 1. Compute Golden Reference across all stages
        for (int i = 0; i < R; i++) begin
            for (int j = 0; j < C; j++) begin
                automatic logic signed [31:0] sum = 32'sd0;
                for (int k = 0; k < k_len; k++) begin
                    sum += 32'(mat_a[i][k]) * 32'(mat_b[k][j]);
                end
                exp_acc[i][j] = sum;
                exp_out[i][j] = golden_ppv(
                    sum, vec_bias[j], relu_en, leaky_en, is_signed, scale_mult, scale_shift, exp_act[i][j]
                );
            end
        end

        // 2. DMA Ingress: Load Matrix A (Target = 2'b00)
        axil_write(ADDR_DMA_INGRESS, {14'd0, a_base, 6'd0, 2'b00});
        for (int k = 0; k < k_len; k++) begin
            automatic logic [63:0] beat_a = 64'd0;
            for (int i = 0; i < R; i++) begin
                beat_a[i*8 +: 8] = mat_a[i][k];
            end
            axis_send_beat(beat_a, (k == k_len - 1));
        end

        // 3. DMA Ingress: Load Matrix B (Target = 2'b01)
        axil_write(ADDR_DMA_INGRESS, {14'd0, b_base, 6'd0, 2'b01});
        for (int k = 0; k < k_len; k++) begin
            automatic logic [63:0] beat_b = 64'd0;
            for (int j = 0; j < C; j++) begin
                beat_b[j*8 +: 8] = mat_b[k][j];
            end
            axis_send_beat(beat_b, (k == k_len - 1));
        end

        // 4. DMA Ingress: Load Bias Vector (Target = 2'b10 -> 4 beats of 64-bit)
        axil_write(ADDR_DMA_INGRESS, {14'd0, 2'd0, bias_base, 6'd0, 2'b10});
        for (int b = 0; b < 4; b++) begin
            automatic logic [63:0] beat_bias;
            beat_bias = {vec_bias[b*2 + 1], vec_bias[b*2]};
            axis_send_beat(beat_bias, (b == 3));
        end

        // 5. Program Tile Descriptors & PPV Registers via AXI4-Lite
        axil_write(ADDR_A_BASE,    {22'd0, a_base});
        axil_write(ADDR_B_BASE,    {22'd0, b_base});
        axil_write(ADDR_BIAS_ADDR, {24'd0, bias_base});
        axil_write(ADDR_K_LEN,     32'(k_len));
        axil_write(ADDR_PPV_CTRL,  {19'd0, scale_shift, 5'd0, is_signed, leaky_en, relu_en});
        axil_write(ADDR_PPV_SCALE, scale_mult);

        // 6. Launch Tile Execution (bit 2=irq_en, bit 0=tile_start)
        axil_write(ADDR_CTRL, {29'd0, use_irq, 1'b0, 1'b1});

             // 7. Wait for Completion (IRQ or Status Polling)
            if (use_irq) begin
                wait (irq_out == 1'b1);
                axil_read(ADDR_STATUS, status_val);
            end else begin
                do begin
                    axil_read(ADDR_STATUS, status_val);
                end while (status_val[1] == 1'b0);
                if (irq_out !== 1'b0) begin
                    $error("[%s] FAIL: irq_out asserted even though irq_en=0!", test_name);
                    local_errors++;
                end
            end

            // ---> PASTE FIX 1 HERE: Wait for PPV pipeline to finish writing all 4 rows into Ping-Pong SRAM <---
            while (status_val[2] == 1'b0) begin
                axil_read(ADDR_STATUS, status_val);
            end

            $display("  [%0t] u_csr STATUS = 0x%08h (busy=%0b, done_sticky=%0b, rd_bank_valid=%0b, sat=%0b)",
                     $time, status_val, status_val[0], status_val[1], status_val[2], status_val[3]);

        // W1C on bit 1 to clear done_sticky / irq_out
        axil_write(ADDR_STATUS, 32'h0000_0002);

        // 8. Capture AXI4-Stream Master Egress Packet (R rows)
        for (int r = 0; r < R; r++) begin
            if (stall_cycles > 0) begin
                m_axis_tready <= 1'b0;
                repeat (stall_cycles) @(posedge clk);
            end
            m_axis_tready <= 1'b1;
            do begin
                @(posedge clk);
            end while (!m_axis_tvalid);

            rx_rows[r] = m_axis_tdata;

            if ((r == R - 1) && !m_axis_tlast) begin
                $error("[%s] FAIL: m_axis_tlast not asserted on final row %0d!", test_name, r);
                local_errors++;
            end else if ((r < R - 1) && m_axis_tlast) begin
                $error("[%s] FAIL: m_axis_tlast asserted prematurely on row %0d!", test_name, r);
                local_errors++;
            end
        end
        m_axis_tready <= 1'b0;

        // Unpack received rows into signed 8-bit matrix
        for (int i = 0; i < R; i++) begin
            for (int j = 0; j < C; j++) begin
                got_egress[i][j] = signed'(rx_rows[i][j*8 +: 8]);
            end
        end

        // 9. Print All Sub-Blocks & Verify Expected vs. Actual RTL
        display_and_verify_all_blocks(k_len, is_signed, data_mismatches);
        local_errors += data_mismatches;

        if (local_errors == 0) begin
            $display("  >>> RESULT [%s]: PASSED (0 mismatches across all sub-blocks)", test_name);
            tests_passed++;
        end else begin
            $display("  >>> RESULT [%s]: FAILED (%0d errors)", test_name, local_errors);
            tests_failed++;
        end

        repeat (5) @(posedge clk);
    end
endtask

// ---------------------------------------------------------
// Main Verification Stimulus Sequence (6 Distinct Streams)
// ---------------------------------------------------------
initial begin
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
    // TEST CASE 1: Standard Signed GEMM + ReLU + IRQ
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
        .scale_mult(32'sd3), .scale_shift(5'd2), .use_irq(1'b1), .stall_cycles(1)
    );

    // =====================================================
    // TEST CASE 2: Corner Case - Minimum K=1 & Polling Mode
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
        .scale_mult(32'sd1), .scale_shift(5'd0), .use_irq(1'b0), .stall_cycles(0)
    );

    // =====================================================
    // TEST CASE 3: Corner Case - Extreme INT8 Saturation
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
        .scale_mult(32'sd10), .scale_shift(5'd4), .use_irq(1'b1), .stall_cycles(0)
    );

    // =====================================================
    // TEST CASE 4: Corner Case - Leaky ReLU (Negative Slope)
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
        .scale_mult(32'sd1), .scale_shift(5'd0), .use_irq(1'b1), .stall_cycles(0)
    );

    // =====================================================
    // TEST CASE 5: Corner Case - Unsigned Output [0..255]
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
        .scale_mult(32'sd1), .scale_shift(5'd0), .use_irq(1'b1), .stall_cycles(0)
    );

    // =====================================================
    // TEST CASE 6: Non-Zero SRAM Offsets + Heavy Backpressure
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
        .test_name("TC6: Non-Zero SRAM Base Offsets + Heavy Egress Stalls (K=8)"),
        .k_len(8), .a_base(10'd32), .b_base(10'd64), .bias_base(8'd8),
        .relu_en(1'b1), .leaky_en(1'b0), .is_signed(1'b1),
        .scale_mult(32'sd5), .scale_shift(5'd3), .use_irq(1'b1), .stall_cycles(3)
    );

    // =====================================================
    // Final Summary Report
    // =====================================================
    $display("\n====================================================================");
    $display(" FINAL REGRESSION SUMMARY");
    $display("--------------------------------------------------------------------");
    $display("   TOTAL TESTS : %0d", tests_passed + tests_failed);
    $display("   PASSED      : %0d", tests_passed);
    $display("   FAILED      : %0d", tests_failed);
    $display("====================================================================");

    if (tests_failed > 0)
        $fatal(1, "REGRESSION FAILED!");
    else
        $finish;
end

// Watchdog Timeout
initial begin
    #200000;
    $fatal(1, "TIMEOUT: Simulation hung!");
end

endmodule
