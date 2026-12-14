module systolic_array_os #(
    parameter int R      = 4,   // Number of Rows (Activations)
    parameter int C      = 8,   // Number of Columns (Weights)
    parameter int DATA_W = 8,
    parameter int ACC_W  = 32
) (
    // Clock and global control
    input  logic                     clk_in,
    input  logic                     rst_n_in,
    input  logic                     en_in,
    input  logic                     clear_acc_in,
    input  logic                     drain_en_in,          // NEW: Shifts results out bottom edge

    // Unskewed Activation Inputs (Left Edge: R rows)
    input  logic signed [DATA_W-1:0] act_in          [R],
    input  logic                     act_valid_in    [R],

    // Unskewed Weight Inputs (Top Edge: C columns)
    input  logic signed [DATA_W-1:0] weight_in       [C],
    input  logic                     weight_valid_in [C],

    // 1D Drained Vector Output (Bottom Edge: C columns -> feeds PPV directly!)
    output logic signed [ACC_W-1:0]  acc_result_out       [C],
    output logic                     acc_result_valid_out [C]
);

    // -------------------------------------------------------------------------
    // 1. Interconnect Wires Between PEs
    // -------------------------------------------------------------------------
    logic signed [DATA_W-1:0] act_grid          [R][C+1];
    logic                     act_valid_grid    [R][C+1];

    logic signed [DATA_W-1:0] weight_grid       [R+1][C];
    logic                     weight_valid_grid [R+1][C];

    // Vertical Accumulator Drain Grid (R+1 rows x C cols)
    logic signed [ACC_W-1:0]  acc_grid          [R+1][C];
    logic                     acc_valid_grid    [R+1][C];

    // -------------------------------------------------------------------------
    // 2. Input Skewing Logic (Triangular Shift Registers)
    // -------------------------------------------------------------------------
    genvar r, c;
    generate
        assign act_grid[0][0]          = act_in[0];
        assign act_valid_grid[0][0]    = act_valid_in[0];

        assign weight_grid[0][0]       = weight_in[0];
        assign weight_valid_grid[0][0] = weight_valid_in[0];

        // Activation Skewing for Rows 1 .. R-1
        for (r = 1; r < R; r++) begin : gen_act_skew
            logic signed [DATA_W-1:0] act_skew       [r];
            logic                     act_valid_skew [r];

            always_ff @(posedge clk_in or negedge rst_n_in) begin
                if (!rst_n_in || clear_acc_in) begin
                    for (int k = 0; k < r; k++) begin
                        act_skew[k]       <= '0;
                        act_valid_skew[k] <= 1'b0;
                    end
                end else if (en_in && !drain_en_in) begin
                    act_skew[0]       <= act_in[r];
                    act_valid_skew[0] <= act_valid_in[r];
                    for (int k = 1; k < r; k++) begin
                        act_skew[k]       <= act_skew[k-1];
                        act_valid_skew[k] <= act_valid_skew[k-1];
                    end
                end
            end

            assign act_grid[r][0]       = act_skew[r-1];
            assign act_valid_grid[r][0] = act_valid_skew[r-1];
        end

        // Weight Skewing for Cols 1 .. C-1
        for (c = 1; c < C; c++) begin : gen_weight_skew
            logic signed [DATA_W-1:0] weight_skew       [c];
            logic                     weight_valid_skew [c];

            always_ff @(posedge clk_in or negedge rst_n_in) begin
                if (!rst_n_in ||clear_acc_in) begin
                    for (int k = 0; k < c; k++) begin
                        weight_skew[k]       <= '0;
                        weight_valid_skew[k] <= 1'b0;
                    end
                end else if (en_in && !drain_en_in) begin
                    weight_skew[0]       <= weight_in[c];
                    weight_valid_skew[0] <= weight_valid_in[c];
                    for (int k = 1; k < c; k++) begin
                        weight_skew[k]       <= weight_skew[k-1];
                        weight_valid_skew[k] <= weight_valid_skew[k-1];
                    end
                end
            end

            assign weight_grid[0][c]       = weight_skew[c-1];
            assign weight_valid_grid[0][c] = weight_valid_skew[c-1];
        end

        // ---------------------------------------------------------------------
        // 3. Top & Bottom Boundary Connections for Accumulator Drain Chain
        // ---------------------------------------------------------------------
        for (c = 0; c < C; c++) begin : gen_acc_boundary
            // Top edge shifts in zeros during drain (automatically clears grid!)
            assign acc_grid[0][c]       = '0;
            assign acc_valid_grid[0][c] = 1'b0;

            // Bottom edge exposes row R-1 directly to the Post-Processing Vector Unit
            assign acc_result_out[c]       = acc_grid[R][c];
            assign acc_result_valid_out[c] = acc_valid_grid[R][c] && drain_en_in;
        end

        // ---------------------------------------------------------------------
        // 4. R x C PE Grid Instantiation
        // ---------------------------------------------------------------------
        for (r = 0; r < R; r++) begin : gen_row
            for (c = 0; c < C; c++) begin : gen_col
                pe_os #(
                    .DATA_W (DATA_W),
                    .ACC_W  (ACC_W)
                ) u_pe (
                    .clk_in               (clk_in),
                    .rst_n_in             (rst_n_in),
                    .en_in                (en_in),
                    .clear_acc_in         (clear_acc_in),
                    .drain_en_in          (drain_en_in),

                    .act_in               (act_grid[r][c]),
                    .act_valid_in         (act_valid_grid[r][c]),
                    .act_out              (act_grid[r][c+1]),
                    .act_valid_out        (act_valid_grid[r][c+1]),

                    .weight_in            (weight_grid[r][c]),
                    .weight_valid_in      (weight_valid_grid[r][c]),
                    .weight_out           (weight_grid[r+1][c]),
                    .weight_valid_out     (weight_valid_grid[r+1][c]),

                    .acc_in               (acc_grid[r][c]),
                    .acc_valid_in         (acc_valid_grid[r][c]),
                    .acc_result_out       (acc_grid[r+1][c]),
                    .acc_result_valid_out (acc_valid_grid[r+1][c])
                );
            end
        end
    endgenerate

endmodule
