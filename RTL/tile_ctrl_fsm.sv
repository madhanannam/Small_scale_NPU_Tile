module tiny_npu_tile_ctrl #(
    parameter int R           = 4,
    parameter int C           = 8,
    parameter int A_ADDR_W    = 10,
    parameter int B_ADDR_W    = 10,
    parameter int BIAS_ADDR_W = 8,
    parameter int K_MAX_W     = 12
)(
    input  logic                   clk,
    input  logic                   rst_n,

    // Tile Descriptor & Status Interface
    input  logic                   tile_start,
    input  logic [A_ADDR_W-1:0]    a_base_addr,
    input  logic [B_ADDR_W-1:0]    b_base_addr,
    input  logic [BIAS_ADDR_W-1:0] bias_addr,
    input  logic [K_MAX_W-1:0]     k_len,         // Must be >= 1
    output logic                   tile_busy,
    output logic                   tile_done,

    // Front-End SRAM Read Control
    output logic                   a_rd_en,
    output logic [A_ADDR_W-1:0]    a_rd_addr,
    output logic                   b_rd_en,
    output logic [B_ADDR_W-1:0]    b_rd_addr,
    output logic                   bias_rd_en,
    output logic [BIAS_ADDR_W-1:0] bias_rd_addr,

    // Systolic Array OS Control
    output logic                   clear_acc,
    output logic                   en_in,         // Advances skew regs & PE mesh
    output logic                   feed_valid,    // 1 = pass SRAM data; 0 = gate inputs to 0 during FLUSH real SRAM data enters the skew registers).
    output logic                   drain_en,      // Shifts 1 row out of systolic_array_os

    // Ping-Pong Output SRAM Handshake
    output logic                   drain_req,
    input  logic                   drain_ready
);

    // Worst-case propagation from row 0, col 0 through skew registers to row R-1, col C-1:
    // (R - 1) row skew + (C - 1) col skew + 1 cycle = R + C - 1
    localparam int FLUSH_CYCLES = R + C - 1; // 4 + 8 - 1 = 11 cycles

    typedef enum logic [2:0] {
        ST_IDLE  = 3'd0,
        ST_CLEAR = 3'd1,
        ST_FEED  = 3'd2,
        ST_FLUSH = 3'd3,
        ST_DRAIN = 3'd4
    } state_t;

    state_t state, next_state;

    // Latched Tile Descriptor Registers
    logic [A_ADDR_W-1:0]    a_base_q;
    logic [B_ADDR_W-1:0]    b_base_q;
    logic [BIAS_ADDR_W-1:0] bias_addr_q;
    logic [K_MAX_W-1:0]     k_len_q;

    // Phase Counters
    logic [K_MAX_W-1:0]                  k_cnt;
    logic [$clog2(FLUSH_CYCLES+1)-1:0]   flush_cnt;
    logic [$clog2(R+1)-1:0]              drain_cnt;

    // 1-Cycle Delayed Tracking for Synchronous SRAM Read Latency
    logic feed_pipe_q;
    logic flush_pipe_q;

    // ---------------------------------------------------------
    // State Register
    // ---------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) state <= ST_IDLE;
        else        state <= next_state;
    end

    // ---------------------------------------------------------
    // Next-State Combinational Logic
    // ---------------------------------------------------------
    always_comb begin
        next_state = state; //default for evry cycle
        case (state)
            ST_IDLE: begin
                if (tile_start)
                    next_state = ST_CLEAR; //it will override the default
            end

            ST_CLEAR: begin
                next_state = ST_FEED;
            end

            ST_FEED: begin
                if (k_cnt == k_len_q - 1'b1)
                    next_state = ST_FLUSH;
            end

            ST_FLUSH: begin
                if (flush_cnt == FLUSH_CYCLES - 1)
                    next_state = ST_DRAIN;
            end

            ST_DRAIN: begin
                if (drain_ready && (drain_cnt == R - 1))
                    next_state = ST_IDLE;
            end

            default: next_state = ST_IDLE;
        endcase
    end

    // ---------------------------------------------------------
    // Counters, Descriptor Capture & Pipeline Alignment
    // ---------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            a_base_q     <= '0;
            b_base_q     <= '0;
            bias_addr_q  <= '0;
            k_len_q      <= '0;
            k_cnt        <= '0;
            flush_cnt    <= '0;
            drain_cnt    <= '0;
            feed_pipe_q  <= 1'b0;
            flush_pipe_q <= 1'b0;
            tile_done    <= 1'b0;
        end else begin
            tile_done    <= 1'b0;

            // Align systolic array enable with 1-cycle SRAM read latency
            feed_pipe_q  <= (state == ST_FEED);
            flush_pipe_q <= (state == ST_FLUSH);

            case (state)
                ST_IDLE: begin
                    k_cnt     <= '0;
                    flush_cnt <= '0;
                    drain_cnt <= '0;
                    if (tile_start) begin
                        a_base_q    <= a_base_addr;
                        b_base_q    <= b_base_addr;
                        bias_addr_q <= bias_addr;
                        k_len_q     <= k_len;
                    end
                end

                ST_CLEAR: begin
                    k_cnt <= '0;
                end

                ST_FEED: begin
                    if (k_cnt < k_len_q - 1'b1) //0< 4-1 then cnt = 0+1 till reaching 3
                        k_cnt <= k_cnt + 1'b1;
                    else
                        flush_cnt <= '0;
                end

                ST_FLUSH: begin
                    if (flush_cnt < FLUSH_CYCLES - 1)
                        flush_cnt <= flush_cnt + 1'b1;
                    else
                        drain_cnt <= '0;
                end

                ST_DRAIN: begin
                    if (drain_ready) begin
                        if (drain_cnt < R - 1) begin
                            drain_cnt <= drain_cnt + 1'b1;
                        end else begin
                            tile_done <= 1'b1;
                        end
                    end
                end

                default: ;
            endcase
        end
    end

    // ---------------------------------------------------------
    // Output Control Assignments
    // ---------------------------------------------------------
    assign tile_busy    = (state != ST_IDLE);

    // Clear accumulators & fetch bias vector during ST_CLEAR
    assign clear_acc    = (state == ST_CLEAR);
    assign bias_rd_en   = (state == ST_CLEAR);
    assign bias_rd_addr = bias_addr_q;

    // Stream A & B addresses during ST_FEED
    assign a_rd_en      = (state == ST_FEED);
    assign a_rd_addr = A_ADDR_W'(a_base_q + A_ADDR_W'(k_cnt)); // base_q <= base_adder ==> we are getting from csr which is fixed number.

    assign b_rd_en      = (state == ST_FEED);
    assign b_rd_addr = B_ADDR_W'(b_base_q + B_ADDR_W'(k_cnt));

    // Array runs during delayed FEED beats and FLUSH beats;
    // feed_valid masks SRAM output to 0 during FLUSH so stale words don't accumulate
    assign en_in        = feed_pipe_q || flush_pipe_q;
    assign feed_valid   = feed_pipe_q;

    // Drain handshake with ping_pong_output_sram
    assign drain_req    = (state == ST_DRAIN);
    assign drain_en     = (state == ST_DRAIN) && drain_ready;

endmodule
