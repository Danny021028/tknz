`timescale 1ns/1ps

module embedding_similarity #(
    parameter int SIMILARITY_WIDTH = 32,
    parameter int EMBED_DIM        = 2048,
    parameter int EXPORTED_TOKENS  = 128256,
    parameter int TOKENS_PER_CHUNK = 1024,
    parameter int GROUP_SIZE       = 64,
    parameter int PAIR_FIFO_DEPTH  = 256
)(
    input  logic                        clk,
    input  logic                        rst_n,
    input  logic                        token_valid,
    input  logic                        token_done,
    input  logic [31:0]                 token_id,
    output logic                        sim_valid,
    output logic [31:0]                 left_token_id,
    output logic [31:0]                 right_token_id,
    output logic [SIMILARITY_WIDTH-1:0] similarity_bits
);

    localparam logic [31:0] INVALID_ID = 32'hFFFFFFFF;
    localparam int CHUNK_WORDS = TOKENS_PER_CHUNK * EMBED_DIM;
    localparam int LANES = GROUP_SIZE;
    localparam int NUM_GROUPS = EMBED_DIM / GROUP_SIZE;
    localparam int SCALES_PER_TOKEN = NUM_GROUPS;
    localparam int SCALE_CHUNK_WORDS = TOKENS_PER_CHUNK * SCALES_PER_TOKEN;

    logic [7:0]  left_q_chunk_mem       [0:CHUNK_WORDS-1];
    logic [7:0]  right_q_chunk_mem      [0:CHUNK_WORDS-1];
    logic [31:0] left_scale_chunk_mem   [0:SCALE_CHUNK_WORDS-1];
    logic [31:0] right_scale_chunk_mem  [0:SCALE_CHUNK_WORDS-1];

    logic [31:0] pair_left_fifo  [0:PAIR_FIFO_DEPTH-1];
    logic [31:0] pair_right_fifo [0:PAIR_FIFO_DEPTH-1];

    logic        prev_valid;
    logic [31:0] prev_token_id;

    logic        compute_busy;
    logic [31:0] active_left_token_id;
    logic [31:0] active_right_token_id;
    logic [31:0] group_idx;
    logic [31:0] fifo_count;
    logic [31:0] fifo_head;
    logic [31:0] fifo_tail;

    shortreal accum_value;
    logic [31:0] accum_bits;
    logic [31:0] group_sum_bits;

    task automatic load_left_chunk(input int chunk_idx);
        string q_path;
        string s_path;
        begin
            q_path = $sformatf("embedding_q8_%0d.mem", chunk_idx);
            s_path = $sformatf("embedding_scale_%0d.mem", chunk_idx);
            $readmemh(q_path, left_q_chunk_mem);
            $readmemh(s_path, left_scale_chunk_mem);
        end
    endtask

    task automatic load_right_chunk(input int chunk_idx);
        string q_path;
        string s_path;
        begin
            q_path = $sformatf("embedding_q8_%0d.mem", chunk_idx);
            s_path = $sformatf("embedding_scale_%0d.mem", chunk_idx);
            $readmemh(q_path, right_q_chunk_mem);
            $readmemh(s_path, right_scale_chunk_mem);
        end
    endtask

    function automatic shortreal left_value(
        input logic [31:0] tok,
        input int          dim_idx
    );
        int local_tok_idx;
        int local_idx;
        int scale_idx;
        shortreal scale_val;
        integer q_signed;
        begin
            local_tok_idx = tok % TOKENS_PER_CHUNK;
            local_idx     = local_tok_idx * EMBED_DIM + dim_idx;
            scale_idx     = local_tok_idx * SCALES_PER_TOKEN + (dim_idx / GROUP_SIZE);
            scale_val     = $bitstoshortreal(left_scale_chunk_mem[scale_idx]);
            q_signed      = $signed(left_q_chunk_mem[local_idx]);
            left_value    = scale_val * q_signed;
        end
    endfunction

    function automatic shortreal right_value(
        input logic [31:0] tok,
        input int          dim_idx
    );
        int local_tok_idx;
        int local_idx;
        int scale_idx;
        shortreal scale_val;
        integer q_signed;
        begin
            local_tok_idx = tok % TOKENS_PER_CHUNK;
            local_idx     = local_tok_idx * EMBED_DIM + dim_idx;
            scale_idx     = local_tok_idx * SCALES_PER_TOKEN + (dim_idx / GROUP_SIZE);
            scale_val     = $bitstoshortreal(right_scale_chunk_mem[scale_idx]);
            q_signed      = $signed(right_q_chunk_mem[local_idx]);
            right_value   = scale_val * q_signed;
        end
    endfunction

    function automatic [31:0] group_dot_bits(
        input logic [31:0] left_id_in,
        input logic [31:0] right_id_in,
        input logic [31:0] group_idx_in
    );
        shortreal lane_sum;
        shortreal left_v;
        shortreal right_v;
        int dim_base;
        int lane_idx;
        begin
            lane_sum = 0.0;
            dim_base = group_idx_in * LANES;
            for (lane_idx = 0; lane_idx < LANES; lane_idx = lane_idx + 1) begin
                left_v  = left_value(left_id_in, dim_base + lane_idx);
                right_v = right_value(right_id_in, dim_base + lane_idx);
                lane_sum = lane_sum + (left_v * right_v);
            end
            group_dot_bits = $shortrealtobits(lane_sum);
        end
    endfunction

    always_ff @(posedge clk or negedge rst_n) begin
        integer left_chunk_idx;
        integer right_chunk_idx;
        shortreal group_sum;
        shortreal acc_next;
        if (!rst_n) begin
            prev_valid           <= 1'b0;
            prev_token_id        <= INVALID_ID;
            compute_busy         <= 1'b0;
            active_left_token_id <= INVALID_ID;
            active_right_token_id <= INVALID_ID;
            group_idx            <= 32'd0;
            fifo_count           <= 32'd0;
            fifo_head            <= 32'd0;
            fifo_tail            <= 32'd0;
            sim_valid            <= 1'b0;
            left_token_id        <= INVALID_ID;
            right_token_id       <= INVALID_ID;
            similarity_bits      <= '0;
            accum_value          <= 0.0;
            accum_bits           <= 32'd0;
            group_sum_bits       <= 32'd0;
        end else begin
            sim_valid <= 1'b0;

            if (token_valid) begin
                if (prev_valid && (fifo_count < PAIR_FIFO_DEPTH)) begin
                    pair_left_fifo[fifo_tail]  <= prev_token_id;
                    pair_right_fifo[fifo_tail] <= token_id;
                    fifo_tail <= (fifo_tail + 1 == PAIR_FIFO_DEPTH) ? 32'd0 : (fifo_tail + 1);
                    fifo_count <= fifo_count + 1;
                end
                prev_valid    <= 1'b1;
                prev_token_id <= token_id;
            end

            if (token_done) begin
                prev_valid    <= 1'b0;
                prev_token_id <= INVALID_ID;
            end

            if (!compute_busy && (fifo_count != 0) && !token_valid) begin
                active_left_token_id <= pair_left_fifo[fifo_head];
                active_right_token_id <= pair_right_fifo[fifo_head];
                left_token_id  <= pair_left_fifo[fifo_head];
                right_token_id <= pair_right_fifo[fifo_head];

                left_chunk_idx  = pair_left_fifo[fifo_head] / TOKENS_PER_CHUNK;
                right_chunk_idx = pair_right_fifo[fifo_head] / TOKENS_PER_CHUNK;
                load_left_chunk(left_chunk_idx);
                load_right_chunk(right_chunk_idx);

                fifo_head    <= (fifo_head + 1 == PAIR_FIFO_DEPTH) ? 32'd0 : (fifo_head + 1);
                fifo_count   <= fifo_count - 1;
                group_idx    <= 32'd0;
                accum_value  <= 0.0;
                accum_bits   <= 32'd0;
                group_sum_bits <= 32'd0;
                compute_busy <= 1'b1;
            end else if (compute_busy) begin
                group_sum = $bitstoshortreal(group_dot_bits(active_left_token_id, active_right_token_id, group_idx));
                acc_next  = accum_value + group_sum;

                group_sum_bits <= $shortrealtobits(group_sum);
                accum_value    <= acc_next;
                accum_bits     <= $shortrealtobits(acc_next);

                if (group_idx + 1 == NUM_GROUPS) begin
                    similarity_bits <= $shortrealtobits(acc_next);
                    sim_valid       <= 1'b1;
                    compute_busy    <= 1'b0;
                end else begin
                    group_idx <= group_idx + 1;
                end
            end
        end
    end
endmodule
