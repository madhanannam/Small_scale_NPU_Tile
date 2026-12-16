module tiny_npu_dma_shim #(
    parameter int R           = 4,
    parameter int C           = 8,
    parameter int DATA_W      = 8,
    parameter int ACC_W       = 32,
    parameter int AXIS_DATA_W = 64,   // C * DATA_W = 64 bits
    parameter int A_ADDR_W    = 10,
    parameter int B_ADDR_W    = 10,
    parameter int BIAS_ADDR_W = 8,
    parameter int ROW_W       = $clog2(R)
)(
    input  logic                     clk,
    input  logic                     rst_n,
    input  logic                     soft_clear,

    // ---------------------------------------------------------
    // CSR Configuration Interface
    // ---------------------------------------------------------
    input  logic [1:0]               dma_target_sel, // 0=A, 1=B, 2=Bias
    input  logic [9:0]               dma_start_addr,
    input  logic                     dma_addr_load,

    // ---------------------------------------------------------
    // AXI4-Stream Slave (DMA MM2S -> Front-End SRAMs)
    // ---------------------------------------------------------
    input  logic [AXIS_DATA_W-1:0]   s_axis_tdata,
    input  logic                     s_axis_tvalid,
    output logic                     s_axis_tready,
    input  logic                     s_axis_tlast,

    // Front-End SRAM Write Ports
    output logic                     a_wr_en,
    output logic [A_ADDR_W-1:0]      a_wr_addr,
    output logic [R*DATA_W-1:0]      a_wr_data,

    output logic                     b_wr_en,
    output logic [B_ADDR_W-1:0]      b_wr_addr,
    output logic [C*DATA_W-1:0]      b_wr_data,

    output logic                     bias_wr_en,
    output logic [BIAS_ADDR_W-1:0]   bias_wr_addr,
    output logic [C*ACC_W-1:0]       bias_wr_data,

    // ---------------------------------------------------------
    // Ping-Pong Output SRAM Read Interface
    // ---------------------------------------------------------
    input  logic                     rd_bank_valid,
    output logic [ROW_W-1:0]         rd_row_addr,
    output logic                     rd_en,
    input  logic [C*DATA_W-1:0]      rd_data_out,
    output logic                     rd_bank_done_ack,

    // ---------------------------------------------------------
    // AXI4-Stream Master (Ping-Pong Output SRAM -> DMA S2MM)
    // ---------------------------------------------------------
    output logic [AXIS_DATA_W-1:0]   m_axis_tdata,
    output logic                     m_axis_tvalid,
    input  logic                     m_axis_tready,
    output logic                     m_axis_tlast
);

    // =========================================================
    // 1. INGRESS PATH: AXI4-Stream Slave -> A / B / Bias SRAMs
    // =========================================================
    logic [9:0]           wr_addr_q;
    logic [1:0]           bias_beat_cnt;
    logic [3*64-1:0]      bias_shift_q;   // Holds first 3 x 64-bit beats
    logic                 s_axis_fire;

    assign s_axis_tready = 1'b1; // Always ready (1R1W SRAMs accept full-rate bursts)
    assign s_axis_fire   = s_axis_tvalid && s_axis_tready;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_addr_q     <= 10'd0;
            bias_beat_cnt <= 2'd0;
            bias_shift_q  <= '0;
            a_wr_en       <= 1'b0;
            a_wr_addr     <= '0;
            a_wr_data     <= '0;
            b_wr_en       <= 1'b0;
            b_wr_addr     <= '0;
            b_wr_data     <= '0;
            bias_wr_en    <= 1'b0;
            bias_wr_addr  <= '0;
            bias_wr_data  <= '0;
        end else begin
            // Default single-cycle write strobes
            a_wr_en    <= 1'b0;
            b_wr_en    <= 1'b0;
            bias_wr_en <= 1'b0;

            if (soft_clear || dma_addr_load) begin
                wr_addr_q     <= dma_start_addr;
                bias_beat_cnt <= 2'd0;
            end else if (s_axis_fire) begin
                case (dma_target_sel)
                    2'b00: begin // Input SRAM (A): 32-bit per beat
                        a_wr_en   <= 1'b1;
                        a_wr_addr <= wr_addr_q[A_ADDR_W-1:0];
                        a_wr_data <= s_axis_tdata[R*DATA_W-1:0];
                        wr_addr_q <= wr_addr_q + 10'd1;
                    end

                    2'b01: begin // Weight SRAM (B): 64-bit per beat
                        b_wr_en   <= 1'b1;
                        b_wr_addr <= wr_addr_q[B_ADDR_W-1:0];
                        b_wr_data <= s_axis_tdata[C*DATA_W-1:0];
                        wr_addr_q <= wr_addr_q + 10'd1;
                    end

                    2'b10: begin // Bias SRAM: 4 x 64-bit beats = 256-bit word
                        if (bias_beat_cnt == 2'd3) begin
                            bias_wr_en    <= 1'b1;
                            bias_wr_addr  <= wr_addr_q[BIAS_ADDR_W-1:0];
                            bias_wr_data  <= {s_axis_tdata, bias_shift_q};
                            bias_beat_cnt <= 2'd0;
                            wr_addr_q     <= wr_addr_q + 10'd1;
                        end else begin
                            bias_shift_q[bias_beat_cnt*64 +: 64] <= s_axis_tdata;
                            bias_beat_cnt <= bias_beat_cnt + 2'd1;
                        end
                    end

                    default: ;
                endcase

                // Reset sub-word beat counter cleanly if a packet ends early
                if (s_axis_tlast) begin
                    bias_beat_cnt <= 2'd0;
                end
            end
        end
    end

    // =========================================================
    // 2. EGRESS PATH: Ping-Pong Output SRAM -> AXI4-Stream Master
    // =========================================================
    typedef enum logic [1:0] {
        EG_IDLE     = 2'd0,
        EG_PREFETCH = 2'd1,
        EG_STREAM   = 2'd2
    } eg_state_t;

    eg_state_t         eg_state;
    logic [ROW_W-1:0]  stream_row_q;
    logic              m_axis_fire;

    assign m_axis_fire = m_axis_tvalid && m_axis_tready;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            eg_state         <= EG_IDLE;
            stream_row_q     <= '0;
            rd_row_addr      <= '0;
            rd_en            <= 1'b0;
            m_axis_tvalid    <= 1'b0;
            rd_bank_done_ack <= 1'b0;
        end else if (soft_clear) begin
            eg_state         <= EG_IDLE;
            stream_row_q     <= '0;
            rd_row_addr      <= '0;
            rd_en            <= 1'b0;
            m_axis_tvalid    <= 1'b0;
            rd_bank_done_ack <= 1'b0;
        end else begin
            rd_en            <= 1'b0;
            rd_bank_done_ack <= 1'b0;

            case (eg_state)
                EG_IDLE: begin
                    m_axis_tvalid <= 1'b0;
                    stream_row_q  <= '0;
                    if (rd_bank_valid && !rd_bank_done_ack) begin //bug fixedby adding "!rd_bank_done_ack". BUG:In tiny_npu_dma_shim.sv, EG_IDLE started prefetching Row 0 one cycle early on the still-asserted rd_bank_valid of the retiring bank before the registered rd_bank_done_ack pulse flipped rd_bank to the new bank, which we fixed by gating the transition with if (rd_bank_valid && !rd_bank_done_ack).
                        rd_row_addr <= '0;
                        rd_en       <= 1'b1;
                        eg_state    <= EG_PREFETCH;
                    end
                end

                EG_PREFETCH: begin
                    // SRAM read data for stream_row_q is now valid on rd_data_out
                    m_axis_tvalid <= 1'b1;
                    eg_state      <= EG_STREAM;
                end

                EG_STREAM: begin
                    if (m_axis_fire) begin
                        if (stream_row_q == ROW_W'(R - 1)) begin
                            m_axis_tvalid    <= 1'b0;
                            rd_bank_done_ack <= 1'b1;
                            eg_state         <= EG_IDLE;
                        end else begin
                            stream_row_q  <= stream_row_q + ROW_W'(1);
                            rd_row_addr   <= stream_row_q + ROW_W'(1);
                            rd_en         <= 1'b1;
                            m_axis_tvalid <= 1'b0;
                            eg_state      <= EG_PREFETCH;
                        end
                    end
                end

                default: eg_state <= EG_IDLE;
            endcase
        end
    end

    assign m_axis_tdata = rd_data_out;
    assign m_axis_tlast = m_axis_tvalid && (stream_row_q == ROW_W'(R - 1));

endmodule
