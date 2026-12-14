module ping_pong_output_sram #(
    parameter int R      = 4,   // Rows per tile
    parameter int C      = 8,   // Columns (lanes) per row
    parameter int DATA_W = 8,
    parameter int ROW_W  = $clog2(R)
) (
    input  logic                    clk,
    input  logic                    rst_n,
    input  logic                    clear_i,

    // Producer Interface (From Post-Processing Vector Unit)
    input  logic                    ppv_valid_in,
    input  logic [C*DATA_W-1:0]     ppv_data_in,
    input  logic                    ppv_sat_in,
    output logic                    ppv_ready,          // 1 = Write bank is free for a full tile

    // Consumer Interface (To Host CPU / Next Layer / DMA)
    output logic                    rd_bank_valid,      // 1 = Current read bank has a finished tile
    output logic                    rd_bank_sat,        // 1 = Saturation occurred in current read tile
    input  logic [ROW_W-1:0]        rd_row_addr,        // Random/strided row address (0..3)
    input  logic                    rd_en,
    output logic [C*DATA_W-1:0]     rd_data_out,
    input  logic                    rd_bank_done_ack    // Pulse 1 when consumer finishes reading bank
);

    // Bank Ownership & Status Registers
    logic [1:0]       bank_valid;     // 1 = Bank holds unread tile, 0 = Free for PPV
    logic [1:0]       bank_sat;       // Sticky saturation flag per bank
    logic             wr_bank;        // 0 = Bank 0, 1 = Bank 1
    logic             rd_bank;        // 0 = Bank 0, 1 = Bank 1
    logic [ROW_W-1:0] wr_row_ptr;     // Counts down 3 -> 2 -> 1 -> 0 during drain

    // Backpressure: Current write bank must be free before starting a drain // these three signals are doing pure magic.
    assign ppv_ready     = !bank_valid[wr_bank]; //check bit[0] of bank valid, if bit[o] value is o then ppv_ready is 1. if bit[0] value is 1 then ppv_ready is 0 which indicated bank0 is full(bit[0] for bank o and bit[1] is for bank 1)
    assign rd_bank_valid = bank_valid[rd_bank];
    assign rd_bank_sat   = bank_sat[rd_bank];

    // Write & Read Bank Chip Selects
    logic bank0_wr_en, bank1_wr_en;
    logic bank0_rd_en, bank1_rd_en;
    logic [C*DATA_W-1:0] bank0_rd_data, bank1_rd_data;

    assign bank0_wr_en = ppv_valid_in && !bank_valid[0] && (wr_bank == 1'b0);
    assign bank1_wr_en = ppv_valid_in && !bank_valid[1] && (wr_bank == 1'b1);

    assign bank0_rd_en = rd_en && (rd_bank == 1'b0);
    assign bank1_rd_en = rd_en && (rd_bank == 1'b1);

    // Register rd_bank by 1 cycle to align with synchronous SRAM read latency
    logic rd_bank_d;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            rd_bank_d <= 1'b0;
        else if (rd_en)
            rd_bank_d <= rd_bank;
    end
    assign rd_data_out = rd_bank_d ? bank1_rd_data : bank0_rd_data;

    // Ping-Pong Bank Ownership FSM
    logic wr_tile_complete;
    assign wr_tile_complete = ppv_valid_in && !bank_valid[wr_bank] && (wr_row_ptr == '0); // can keep this line inside if block line 76 to be more clean.

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bank_valid <= 2'b00;
            bank_sat   <= 2'b00;
            wr_bank    <= 1'b0;
            rd_bank    <= 1'b0;
            wr_row_ptr <= ROW_W'(R - 1); // Start at Row 3 (bottom row drains first)
        end else if(clear_i) begin
            wr_row_ptr <= ROW_W'(R - 1);
        end else begin
            // 1. Producer (PPV) Write Tracking
            if (ppv_valid_in && !bank_valid[wr_bank]) begin
                bank_sat[wr_bank] <= bank_sat[wr_bank] | ppv_sat_in;

                if (wr_row_ptr == '0) begin
                    // Last row (Row 0) written: hand bank to reader & flip write bank
                    bank_valid[wr_bank] <= 1'b1;
                    wr_row_ptr          <= ROW_W'(R - 1); //reset ptr to Rows-1, remember we are counting from R-1 to 0
                    wr_bank             <= ~wr_bank;
                end else begin
                    wr_row_ptr <= wr_row_ptr - 1'b1;
                end
            end

            // 2. Consumer (Reader) Release Handoff
            if (rd_bank_done_ack && bank_valid[rd_bank]) begin
                // Note: If wr_tile_complete happens on same cycle on the OTHER bank,
                // both assignments target distinct bits of bank_valid safely.
                bank_valid[rd_bank] <= 1'b0;
                bank_sat[rd_bank]   <= 1'b0;
                rd_bank             <= ~rd_bank;
            end
        end
    end

    // =========================================================================
    // Dual Independent Output SRAM Banks (Bank 0 & Bank 1)
    // =========================================================================
    sram #(
        .LANES  (C),
        .DATA_W (DATA_W),
        .DEPTH  (R)
    ) u_bank0_sram (
        .clk     (clk),
        .wr_en   (bank0_wr_en),
        .wr_addr (wr_row_ptr),
        .wr_data (ppv_data_in),
        .rd_en   (bank0_rd_en),
        .rd_addr (rd_row_addr),
        .rd_data (bank0_rd_data)
    );

    sram #(
        .LANES  (C),
        .DATA_W (DATA_W),
        .DEPTH  (R)
    ) u_bank1_sram (
        .clk     (clk),
        .wr_en   (bank1_wr_en),
        .wr_addr (wr_row_ptr),
        .wr_data (ppv_data_in),
        .rd_en   (bank1_rd_en),
        .rd_addr (rd_row_addr),
        .rd_data (bank1_rd_data)
    );

endmodule
