module post_proc_vector #(
    parameter int LANES = 8  // Number of parallel elements exiting the systolic array
) (
    input  logic               clk,
    input  logic               rst_n,

    // Handshake / Control
    input  logic               valid_in,
    output logic               valid_out,

    // Software Configuration Registers (Pre-loaded before inference)
    input  logic               relu_en,          // 1 = Enable ReLU, 0 = Bypass
    input  logic               leaky_en,         // 1 = Leaky ReLU (>> 2), 0 = Standard ReLU (0)
    input  logic               is_signed,        // 1 = Signed INT32->INT8, 0 = Unsigned UINT32->UINT8
    input  logic signed [31:0] scale_mult,       // Multiplier (e.g., 25)
    input  logic        [4:0]  scale_shift,      // Right shift amount (e.g., 6 for ÷64)

    // Vector Data Inputs (From Systolic Array & Bias SRAM)
    input  logic signed [31:0] systolic_in [LANES],
    input  logic signed [31:0] bias_in     [LANES],

    // Vector Data Output (To Activation SRAM)
    output logic        [7:0]  data_out    [LANES],
    output logic               sat_flag    [LANES]   // NEW: 1 = Clamping occurred on this lane
);

    // Pipeline Stage Registers
    logic signed [31:0] stage1_bias  [LANES];
    logic signed [31:0] stage2_relu  [LANES];
    logic signed [31:0] stage3_scale [LANES];
    logic        [7:0]  stage4_clamp [LANES];
    logic               stage4_sat   [LANES];

    // Valid signal pipeline shift register
    logic [3:0] valid_pipe;
    

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_pipe <= 4'b0000;
        end else begin
            valid_pipe <= {valid_pipe[2:0], valid_in};
        end
    end
    assign valid_out = valid_pipe[3];

    // Generate parallel processing lanes
    genvar i;
    generate
        for (i = 0; i < LANES; i++) begin : gen_lanes

            // =================================================================
            // STAGE 1: Bias Addition (32-bit)
            // =================================================================
            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    stage1_bias[i] <= 32'sd0;
                end else if (valid_in) begin
                    stage1_bias[i] <= systolic_in[i] + bias_in[i];
                end
            end

            // =================================================================
            // STAGE 2: Activation Function (Standard or Leaky ReLU)
            // =================================================================
            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    stage2_relu[i] <= 32'sd0;
                end else if (valid_pipe[0]) begin
                    // Check MSB (bit 31) for negative numbers when in signed mode
                    if (relu_en && is_signed && stage1_bias[i][31]) begin
                        if (leaky_en)
                            stage2_relu[i] <= stage1_bias[i] >>> 2; // Arithmetic shift (÷ 4)
                        else
                            stage2_relu[i] <= 32'sd0;               // Standard ReLU (0)
                    end else begin
                        stage2_relu[i] <= stage1_bias[i];           // Pass through
                    end
                end
            end

            // =================================================================
            // STAGE 3: Re-quantization (Scale & Shift with Rounding)
            // =================================================================
            logic signed [63:0] mult_64;
            logic signed [63:0] round_offset;
            logic signed [63:0] shifted_64;

            always_comb begin
                if (is_signed)
                    mult_64 = stage2_relu[i] * scale_mult;
                else
                    mult_64 = $signed({1'b0, stage2_relu[i]}) * $signed({1'b0, scale_mult});

                //LINE 1: Add 0.5 in fixed-point before shifting for round-to-nearest (e.g., 1 << (6-1) = 32) we are adding this result to our mult_64 before deviding(right shifting)
                round_offset = (scale_shift > 0) ? (64'sd1 <<< (scale_shift - 1)) : 64'sd0;
		// LINE 2: Add "0.5" BEFORE shifting right to divide by 2^scale_shift
                shifted_64   = (mult_64 + round_offset) >>> scale_shift;
            end

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    stage3_scale[i] <= 32'sd0;
                end else if (valid_pipe[1]) begin
                    stage3_scale[i] <= shifted_64[31:0];
                end
            end

            // =================================================================
            // STAGE 4: Clamping / Saturation (32-bit -> 8-bit)
            // =================================================================
            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    stage4_clamp[i] <= 8'd0;
		    stage4_sat[i]   <= 1'b0;
                end else if (valid_pipe[2]) begin
                    if (is_signed) begin
                        // Signed INT8 range: -128 to +127
			if (stage3_scale[i] > 32'sd127) begin
                            stage4_clamp[i] <= 8'sd127;
		            stage4_sat[i]   <= 1'b1;
			end
			else if (stage3_scale[i] < -32'sd128)begin
                            stage4_clamp[i] <= -8'sd128;
		    	    stage4_sat[i]   <= 1'b1;
			end
			else begin
                            stage4_clamp[i] <= stage3_scale[i][7:0];
		            stage4_sat[i]   <= 1'b0;
			end
                    end else begin
                        // Unsigned UINT8 range: 0 to 255
			if ($unsigned(stage3_scale[i]) > 32'd255)begin
                            stage4_clamp[i] <= 8'd255;
			    stage4_sat[i]   <= 1'b1;
			end
			else begin
                            stage4_clamp[i] <= stage3_scale[i][7:0];
		            stage4_sat[i]   <= 1'b0;
			end
                    end
                end
            end

            assign data_out[i] = stage4_clamp[i];
	    assign sat_flag[i] = stage4_sat[i];

        end
    endgenerate

endmodule
