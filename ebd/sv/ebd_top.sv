`timescale 1ns/1ps

module ebd_top #(
    parameter int MAX_BYTES        = 512,
    parameter int MAX_TOKENS       = 512,
    parameter int MAX_PAIR_BUCKETS = 524288,
    parameter int MAX_PAIR_ENTRIES = 300000,
    parameter int SIMILARITY_WIDTH = 32,
    parameter int FIFO_DEPTH       = 16,
    parameter int SCORE_W          = 17,
    parameter int LEN_W            = 10
)(
    input  logic       clk,
    input  logic       rst_n,
    input  logic       in_valid,
    input  logic [7:0] in_byte,
    input  logic       in_last,
    output logic       in_ready,
    output logic       tok_valid,
    output logic       tok_done,
    output logic [8*MAX_BYTES-1:0] tok_str,
    output logic [31:0] tok_len,
    output logic [31:0] tok_id,
    output logic [31:0] tok_score_bits,
    output logic       sim_valid,
    output logic [31:0] sim_left_token_id,
    output logic [31:0] sim_right_token_id,
    output logic [SIMILARITY_WIDTH-1:0] sim_bits,
    output logic       busy
);

    logic [7:0]             input_bytes [0:MAX_BYTES-1];
    logic [31:0]            byte_count;
    logic [31:0]            tok_cursor;

    logic                   core_out_valid;
    logic                   core_out_last;
    logic [31:0]            core_out_token_len;
    logic [31:0]            core_out_token_id;

    integer i;
    integer token_len_i;
    integer remain_i;

    tknz_top #(
        .MAX_TOKENS(MAX_TOKENS),
        .MAX_PAIR_BUCKETS(MAX_PAIR_BUCKETS),
        .MAX_PAIR_ENTRIES(MAX_PAIR_ENTRIES),
        .FIFO_DEPTH(FIFO_DEPTH),
        .SCORE_W(SCORE_W),
        .LEN_W(LEN_W)
    ) u_tknz_top (
        .clk(clk),
        .rst_n(rst_n),
        .in_valid(in_valid),
        .in_byte(in_byte),
        .in_last(in_last),
        .in_ready(in_ready),
        .out_valid(core_out_valid),
        .out_last(core_out_last),
        .out_token_len(core_out_token_len),
        .out_token_id(core_out_token_id)
    );

    embedding_similarity #(
        .SIMILARITY_WIDTH(SIMILARITY_WIDTH)
    ) u_embedding_similarity (
        .clk(clk),
        .rst_n(rst_n),
        .token_valid(core_out_valid),
        .token_done(core_out_valid && core_out_last),
        .token_id(core_out_token_id),
        .sim_valid(sim_valid),
        .left_token_id(sim_left_token_id),
        .right_token_id(sim_right_token_id),
        .similarity_bits(sim_bits)
    );

    assign tok_valid      = core_out_valid;
    assign tok_done       = core_out_valid && core_out_last;
    assign tok_len        = core_out_token_len;
    assign tok_id         = core_out_token_id;
    assign tok_score_bits = 32'd0;
    assign busy           = (byte_count != 0) || tok_valid || sim_valid ||
                            u_embedding_similarity.compute_busy ||
                            (u_embedding_similarity.fifo_count != 0);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            byte_count <= 32'd0;
            tok_cursor <= 32'd0;
            tok_str    <= '0;
            for (i = 0; i < MAX_BYTES; i = i + 1)
                input_bytes[i] <= 8'd0;
        end else begin
            if (in_valid && in_ready && (byte_count < MAX_BYTES)) begin
                input_bytes[byte_count] <= in_byte;
                byte_count <= byte_count + 1;
            end

            if (core_out_valid) begin
                tok_str <= '0;

                remain_i = byte_count - tok_cursor;
                if (core_out_token_len < 1)
                    token_len_i = 1;
                else if (core_out_token_len > MAX_BYTES)
                    token_len_i = MAX_BYTES;
                else
                    token_len_i = core_out_token_len;

                if (remain_i < token_len_i)
                    token_len_i = remain_i;
                if (token_len_i < 0)
                    token_len_i = 0;

                for (i = 0; i < MAX_BYTES; i = i + 1) begin
                    if (i < token_len_i)
                        tok_str[8*(MAX_BYTES-i)-1 -: 8] <= input_bytes[tok_cursor+i];
                end

                tok_cursor <= tok_cursor + token_len_i;
            end

            if (core_out_valid && core_out_last) begin
                byte_count <= 32'd0;
                tok_cursor <= 32'd0;
                for (i = 0; i < MAX_BYTES; i = i + 1)
                    input_bytes[i] <= 8'd0;
            end
        end
    end
endmodule
