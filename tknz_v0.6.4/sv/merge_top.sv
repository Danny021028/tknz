`timescale 1ns/1ps

module merge_top #(
    parameter MEM_DIR = "../sim/",
    parameter int MAX_TOKENS       = 512,
    parameter int MAX_PAIR_BUCKETS = 524288,
    parameter int MAX_PAIR_ENTRIES = 300000,
    parameter int FIFO_DEPTH       = 16,
    parameter int SCORE_W          = 17,
    parameter int LEN_W            = 10
)(
    input  logic        clk,
    input  logic        rst_n,

    input  logic        in_valid,
    input  logic [7:0]  in_byte,
    input  logic        in_last,
    output logic        in_ready,

    output logic        out_valid,
    input  logic        out_ready,
    output logic        out_last,
    output logic [31:0] out_token_len,
    output logic [31:0] out_token_id
);

    localparam int FIFO_W = 32 + 1 + SCORE_W;

    logic               byte_out_valid;
    logic               byte_out_ready;
    logic [31:0]        byte_out_token_id;
    logic               byte_out_last;
    logic [SCORE_W-1:0] byte_out_pair_score;

    logic               fifo_out_valid;
    logic               fifo_out_ready;
    logic [31:0]        fifo_out_token_id;
    logic               fifo_out_last;
    logic [SCORE_W-1:0] fifo_out_pair_score;
    logic [FIFO_W-1:0]  fifo_in_data;
    logic [FIFO_W-1:0]  fifo_out_data;

    logic [$clog2(MAX_TOKENS):0] score_load_idx;
    logic               score_clear;
    logic               score_write_en;
    logic [$clog2(MAX_TOKENS):0] score_write_idx;
    logic [SCORE_W-1:0] score_write_rank;
    logic               score_inv_en;
    logic [$clog2(MAX_TOKENS):0] score_inv_idx;
    logic [SCORE_W-1:0] best_score;
    logic               best_valid;
    logic [$clog2(MAX_TOKENS):0] best_idx;

    // One outstanding lookup; owner is held until its response is consumed.
    logic [1:0] req_valid, req_ready, rsp_done;
    logic [31:0] req_left [0:1], req_right [0:1];
    logic lookup_busy, lookup_owner, last_owner, grant_owner;
    logic lookup_start, lookup_done, lookup_match;
    logic [SCORE_W-1:0] lookup_score;

    // Round-robin on simultaneous requests, including standalone merge_top use.
    assign grant_owner = req_valid[0] && req_valid[1] ? !last_owner : req_valid[1];
    assign req_ready[0] = rst_n && !lookup_busy && !grant_owner;
    assign req_ready[1] = rst_n && !lookup_busy && grant_owner;
    assign lookup_start = |(req_valid & req_ready);
    assign rsp_done[0] = lookup_busy && lookup_done && !lookup_owner;
    assign rsp_done[1] = lookup_busy && lookup_done && lookup_owner;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            lookup_busy <= 1'b0;
            lookup_owner <= 1'b0;
            last_owner <= 1'b1;
        end else begin
            if (lookup_start) begin
                lookup_busy <= 1'b1;
                lookup_owner <= grant_owner;
                last_owner <= grant_owner;
            end else if (lookup_done) begin
                lookup_busy <= 1'b0;
            end
        end
    end

    lookup_token #(
        .MAX_PAIR_BUCKETS(MAX_PAIR_BUCKETS), .MAX_PAIR_ENTRIES(MAX_PAIR_ENTRIES),
        .SCORE_W(SCORE_W), .MEM_DIR(MEM_DIR)
    ) u_lookup_token (
        .clk(clk), .rst_n(rst_n), .start(lookup_start),
        .left_token_id(req_left[grant_owner]), .right_token_id(req_right[grant_owner]),
        .done(lookup_done), .match_valid(lookup_match),
        .merge_token_id(), .merge_score_rank(lookup_score)
    );

    byte_token #(
        .MAX_PAIR_BUCKETS(MAX_PAIR_BUCKETS),
        .MAX_PAIR_ENTRIES(MAX_PAIR_ENTRIES),
        .SCORE_W(SCORE_W)
    ) u_byte_token (
        .lookup_req_valid(req_valid[0]), .lookup_req_ready(req_ready[0]),
        .lookup_req_left(req_left[0]), .lookup_req_right(req_right[0]),
        .lookup_done(rsp_done[0]), .lookup_match_valid(lookup_match),
        .lookup_merge_token_id(), .lookup_merge_score_rank(lookup_score),

        .clk(clk),
        .rst_n(rst_n),
        .in_valid(in_valid),
        .in_ready(in_ready),
        .byte_in(in_byte),
        .in_last(in_last),
        .out_valid(byte_out_valid),
        .out_ready(byte_out_ready),
        .out_token_id(byte_out_token_id),
        .out_last(byte_out_last),
        .out_pair_score(byte_out_pair_score)
    );

    assign fifo_in_data = {byte_out_last, byte_out_pair_score, byte_out_token_id};
    assign {fifo_out_last, fifo_out_pair_score, fifo_out_token_id} = fifo_out_data;

    stream_fifo #(
        .WIDTH(FIFO_W),
        .DEPTH(FIFO_DEPTH)
    ) u_stream_fifo (
        .clk(clk),
        .rst_n(rst_n),
        .in_valid(byte_out_valid),
        .in_ready(byte_out_ready),
        .in_data(fifo_in_data),
        .out_valid(fifo_out_valid),
        .out_ready(fifo_out_ready),
        .out_data(fifo_out_data)
    );

    score_select_tree #(
        .MAX_TOKENS(MAX_TOKENS),
        .SCORE_W(SCORE_W)
    ) u_score_select_tree (
        .clk(clk),
        .rst_n(rst_n),
        .clear(score_clear),
        .load_en(fifo_out_valid && fifo_out_ready),
        .load_idx(score_load_idx),
        .load_score(fifo_out_pair_score),
        .write_en(score_write_en),
        .write_idx(score_write_idx),
        .write_score(score_write_rank),
        .inv_en(score_inv_en),
        .inv_idx(score_inv_idx),
        .best_score(best_score),
        .best_valid(best_valid),
        .best_idx(best_idx)
    );

    select_token #(
        .MAX_TOKENS(MAX_TOKENS),
        .MAX_PAIR_BUCKETS(MAX_PAIR_BUCKETS),
        .MAX_PAIR_ENTRIES(MAX_PAIR_ENTRIES),
        .SCORE_W(SCORE_W),
        .LEN_W(LEN_W)
    ) u_select_token (
        .lookup_req_valid(req_valid[1]), .lookup_req_ready(req_ready[1]),
        .lookup_req_left(req_left[1]), .lookup_req_right(req_right[1]),
        .lookup_done(rsp_done[1]), .lookup_match_valid(lookup_match),
        .lookup_merge_score_rank(lookup_score),

        .clk(clk),
        .rst_n(rst_n),
        .in_valid(fifo_out_valid),
        .in_ready(fifo_out_ready),
        .in_token_id(fifo_out_token_id),
        .in_last(fifo_out_last),
        .score_load_idx(score_load_idx),
        .score_clear(score_clear),
        .score_write_en(score_write_en),
        .score_write_idx(score_write_idx),
        .score_write_rank(score_write_rank),
        .score_inv_en(score_inv_en),
        .score_inv_idx(score_inv_idx),
        .best_score(best_score),
        .best_valid(best_valid),
        .best_idx(best_idx),
        .out_valid(out_valid),
        .out_ready(out_ready),
        .out_last(out_last),
        .out_token_len(out_token_len),
        .out_token_id(out_token_id)
    );
endmodule
