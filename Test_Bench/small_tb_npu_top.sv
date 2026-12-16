`timescale 1ns / 1ps

module tb_tiny_npu_top;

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
        input logic signed [31:0] acc,
        input logic signed [31:0] bias,
        input logic               relu_en,
        input logic               leaky_en,
        input logic               is_signed,
        input logic signed [31:0] scale_mult,
        input logic [4:0]         scale_shift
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

            prod = 64'(activated) * 64'(scale_mult);
            if (scale_shift > 5'd0)
                shifted = (prod + (64'sd1 <<< (scale_shift - 5'd1))) >>> scale_shift;
            else
                shifted = prod;

            if (is_signed) begin
                if (shifted > 64'sd127)
                    clamped = 8'sd127;
                else if (shifted < -64'sd128)
                    clamped = -8'sd128;
                else
                    clamped = shifted[7:0];
            end else begin
                if (shifted > 64'sd255)
                    clamped = 8'hFF;
                else if (shifted < 64'sd0)
                    clamped = 8'h00;
                else
                    clamped = shifted[7:0];
            end
            return clamped;
        end
    endfunction

    // ---------------------------------------------------------
    // Test Matrices & End-to-End Verification Sequence
    // ---------------------------------------------------------
    localparam int TEST_K = 6;

    logic signed [7:0]  mat_a    [0:R-1][0:TEST_K-1];
    logic signed [7:0]  mat_b    [0:TEST_K-1][0:C-1];
    logic signed [31:0] vec_bias [0:C-1];
    logic signed [7:0]  exp_out  [0:R-1][0:C-1];
    logic [63:0]        rx_rows  [0:R-1];

    int errors = 0;

    initial begin
        // Initialize Interface Signals
        rst_n          = 1'b0;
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

        // Release Reset
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        $display("====================================================");
        $display(" Starting End-to-End tiny_npu_top Verification");
        $display(" Tile: R=%0d, C=%0d, K=%0d", R, C, TEST_K);
        $display("====================================================");

        // 1. Populate Stimulus Matrices & Compute Golden Output
        for (int i = 0; i < R; i++) begin
            for (int k = 0; k < TEST_K; k++) begin
                mat_a[i][k] = 8'( (i + 1) * 3 - (k * 2) ); // Mix of positive & negative INT8
            end
        end

        for (int k = 0; k < TEST_K; k++) begin
        for (int j = 0; j < C; j++) begin
                mat_b[k][j] = 8'( (j + 1) - (k % 3) * 2 );
            end
        end
        for (int j = 0; j < C; j++) begin
            vec_bias[j] = 32'( (j - 2) * 10 );
        end
        // Requantization params: scale_mult = 3, scale_shift = 2 (x 0.75), ReLU=1, Signed=1
        for (int i = 0; i < R; i++) begin
            for (int j = 0; j < C; j++) begin

                automatic logic signed [31:0] sum = 32'sd0;
                for (int k = 0; k < TEST_K; k++) begin
                    sum += 32'(mat_a[i][k]) * 32'(mat_b[k][j]);
                end
                exp_out[i][j] = golden_ppv(sum, vec_bias[j], 1'b1, 1'b0, 1'b1, 32'sd3, 5'd2);
            end
        end
        // 2. DMA Ingress: Load Input Matrix A (Target = 2'b00, Base Addr = 0)
        axil_write(ADDR_DMA_INGRESS, {14'd0, 10'd0, 6'd0, 2'b00});
        for (int k = 0; k < TEST_K; k++) begin
            automatic logic [63:0] beat_a = 64'd0;
            for (int i = 0; i < R; i++) begin
                beat_a[i*8 +: 8] = mat_a[i][k];
            end
            axis_send_beat(beat_a, (k == TEST_K - 1));
        end
        // 3. DMA Ingress: Load Weight Matrix B (Target = 2'b01, Base Addr = 0)
        axil_write(ADDR_DMA_INGRESS, {14'd0, 10'd0, 6'd0, 2'b01});
        for (int k = 0; k < TEST_K; k++) begin
            automatic logic [63:0] beat_b = 64'd0;
            for (int j = 0; j < C; j++) begin
                beat_b[j*8 +: 8] = mat_b[k][j];
            end
            axis_send_beat(beat_b, (k == TEST_K - 1));
        end
        // 4. DMA Ingress: Load Bias Vector (Target = 2'b10, Base Addr = 0 -> 4 beats of 64-bit)
        axil_write(ADDR_DMA_INGRESS, {14'd0, 10'd0, 6'd0, 2'b10});
        for (int b = 0; b < 4; b++) begin
            automatic logic [63:0] beat_bias;
            beat_bias = {vec_bias[b*2 + 1], vec_bias[b*2]};
            axis_send_beat(beat_bias, (b == 3));
        end
        // 5. Program Tile Descriptors & PPV Registers via AXI4-Lite
        axil_write(ADDR_A_BASE,    32'd0);
        axil_write(ADDR_B_BASE,    32'd0);
        axil_write(ADDR_BIAS_ADDR, 32'd0);
        axil_write(ADDR_K_LEN,     32'(TEST_K));
        // PPV_CTRL: scale_shift=2 ([12:8]), is_signed=1 ([2]), leaky_en=0 ([1]), relu_en=1 ([0])
        axil_write(ADDR_PPV_CTRL,  {19'd0, 5'd2, 5'd0, 1'b1, 1'b0, 1'b1});
        axil_write(ADDR_PPV_SCALE, 32'sd3);
        // 6. Launch Tile Execution with Interrupt Enabled (irq_en=1, tile_start=1)
        $display("[%0t] Launching tile execution via CSR...", $time);
        axil_write(ADDR_CTRL, 32'b0000_0101);
        // 7. Wait for Interrupt & Clear Sticky Done Bit
        wait (irq_out == 1'b1);
        $display("[%0t] IRQ asserted! Reading STATUS register...", $time);
        begin
            logic [31:0] status_val;
            axil_read(ADDR_STATUS, status_val);
            $display("[%0t] STATUS = 0x%08h (busy=%0b, done_sticky=%0b, rd_bank_valid=%0b, sat=%0b)",
                $time, status_val, status_val[0], status_val[1], status_val[2], status_val[3]);
            // W1C on bit [1] to clear irq_out
            axil_write(ADDR_STATUS, 32'h0000_0002);
        end
        // 8. Capture AXI4-Stream Master Egress Packet (R = 4 rows) with Backpressure
        for (int r = 0; r < R; r++) begin
            // Insert 2 cycles of TREADY backpressure on row 2 to verify flow control
            if (r == 2) begin
                m_axis_tready <= 1'b0;
                repeat (2) @(posedge clk);
            end
            m_axis_tready <= 1'b1;
            do begin
                @(posedge clk);
            end while (!m_axis_tvalid);
            rx_rows[r] = m_axis_tdata;
            if ((r == R - 1) && !m_axis_tlast) begin
                $error("FAIL: m_axis_tlast was not asserted on final row %0d!", r);
                errors++;
            end else if ((r < R - 1) && m_axis_tlast) begin
                $error("FAIL: m_axis_tlast asserted prematurely on row %0d!", r);
                errors++;
            end
        end
        m_axis_tready <= 1'b0;
        // 9. Compare Received Output Matrix Against Golden Model
        for (int i = 0; i < R; i++) begin
            for (int j = 0; j < C; j++) begin
                automatic logic signed [7:0] got = signed'(rx_rows[i][j*8 +: 8]);
                if (got !== exp_out[i][j]) begin
                    $error("MISMATCH at [%0d][%0d]: Expected %0d, Got %0d",
                        i, j, exp_out[i][j], got);
                    errors++;
                end
            end
        end
        repeat (5) @(posedge clk);
        if (errors == 0) begin
            $display("====================================================");
            $display(" PASS: All %0d output elements matched golden model!", R * C);
            $display("====================================================");
        end else begin
            $display("====================================================");
            $display(" FAIL: Found %0d mismatches!", errors);
            $display("====================================================");
        end
        $finish;
    end
    // Watchdog Timeout
    initial begin
        #50000;
        $fatal(1, "TIMEOUT: Simulation hung!");
    end
endmodule
