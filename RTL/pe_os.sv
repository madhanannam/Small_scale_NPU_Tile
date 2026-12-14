module pe_os #(
    parameter int DATA_W = 8,
    parameter int ACC_W  = 32
) (
    input  logic                     clk_in,
    input  logic                     rst_n_in,
    input  logic                     en_in,
    input  logic                     clear_acc_in,
    input  logic                     drain_en_in,       // NEW: 1 = Shift accumulators downward

    // Horizontal Activation Forwarding (Left -> Right)
    input  logic signed [DATA_W-1:0] act_in,
    input  logic                     act_valid_in,
    output logic signed [DATA_W-1:0] act_out,
    output logic                     act_valid_out,

    // Vertical Weight Forwarding (Top -> Bottom)
    input  logic signed [DATA_W-1:0] weight_in,
    input  logic                     weight_valid_in,
    output logic signed [DATA_W-1:0] weight_out,
    output logic                     weight_valid_out,

    // Vertical Accumulator Drain Chain (Top -> Bottom)
    input  logic signed [ACC_W-1:0]  acc_in,            // NEW: From PE above (or 0 at top row)
    input  logic                     acc_valid_in,      // NEW: Valid flag from PE above
    output logic signed [ACC_W-1:0]  acc_result_out,
    output logic                     acc_result_valid_out
);

    logic signed [ACC_W-1:0] acc_reg;
    logic                    acc_valid_reg;

    // 1. Systolic Data Forwarding (Activations & Weights)
    always_ff @(posedge clk_in or negedge rst_n_in) begin
        if (!rst_n_in) begin
            act_out          <= '0;
            act_valid_out    <= 1'b0;
            weight_out       <= '0;
            weight_valid_out <= 1'b0;
        end else if (en_in && !drain_en_in) begin
            act_out          <= act_in;
            act_valid_out    <= act_valid_in;
            weight_out       <= weight_in;
            weight_valid_out <= weight_valid_in;
        end else if (drain_en_in) begin
            act_valid_out    <= 1'b0;
            weight_valid_out <= 1'b0;
        end
    end

    // 2. Output-Stationary MAC + Vertical Drain Shift Register
    always_ff @(posedge clk_in or negedge rst_n_in) begin
        if (!rst_n_in) begin
            acc_reg       <= '0;
            acc_valid_reg <= 1'b0;
        end else if (clear_acc_in) begin
            acc_reg       <= '0;
            acc_valid_reg <= 1'b0;
        end else if (drain_en_in) begin
            // DRAIN MODE: Shift accumulator value down from the PE above
            acc_reg       <= acc_in;
            acc_valid_reg <= acc_valid_in;
        end else if (en_in) begin
            // COMPUTE MODE: Multiply-Accumulate when both inputs are valid
            if (act_valid_in && weight_valid_in) begin
                acc_reg       <= acc_reg + (act_in * weight_in);
                acc_valid_reg <= 1'b1;
            end
        end
    end

    assign acc_result_out       = acc_reg;
    assign acc_result_valid_out = acc_valid_reg;

endmodule
