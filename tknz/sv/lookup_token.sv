`timescale 1ns/1ps

module lookup_token #(
    parameter int MAX_PAIR_BUCKETS = 524288,
    parameter int MAX_PAIR_ENTRIES = 300000,
    parameter int SCORE_W          = 17
)(
    input  logic        clk,
    input  logic        rst_n,
    input  logic        start,
    input  logic [31:0] left_token_id,
    input  logic [31:0] right_token_id,
    output logic        done,
    output logic        match_valid,
    output logic [31:0] merge_token_id,
    output logic [SCORE_W-1:0] merge_score_rank
);

    localparam logic [31:0] INVALID_ID = 32'hFFFFFFFF;
    localparam logic [31:0] INVALID_PTR = 32'hFFFFFFFF;
    localparam logic [SCORE_W-1:0] INVALID_SCORE = {SCORE_W{1'b1}};

    logic [31:0] pair_meta        [0:1];
    logic [31:0] pair_bucket_head [0:MAX_PAIR_BUCKETS-1];
    logic [31:0] pair_next        [0:MAX_PAIR_ENTRIES-1];
    logic [31:0] pair_left_id     [0:MAX_PAIR_ENTRIES-1];
    logic [31:0] pair_right_id    [0:MAX_PAIR_ENTRIES-1];
    logic [31:0] pair_merged_id   [0:MAX_PAIR_ENTRIES-1];
    logic [SCORE_W-1:0] pair_score_rank [0:MAX_PAIR_ENTRIES-1];

    logic        busy;
    logic [31:0] search_left_id;
    logic [31:0] search_right_id;
    logic [31:0] entry_idx;
    logic [31:0] bucket_count;
    logic [31:0] entry_count;

    initial begin
        $readmemh("pair_meta.mem",        pair_meta);
        $readmemh("pair_bucket_head.mem", pair_bucket_head);
        $readmemh("pair_next.mem",        pair_next);
        $readmemh("pair_left_id.mem",     pair_left_id);
        $readmemh("pair_right_id.mem",    pair_right_id);
        $readmemh("pair_merged_id.mem",   pair_merged_id);
        $readmemh("pair_score_rank.mem",  pair_score_rank);
    end

    function automatic [31:0] pair_hash(
        input logic [31:0] left_id,
        input logic [31:0] right_id,
        input logic [31:0] bucket_count_in
    );
        logic [31:0] mixed;
        begin
            mixed = ((left_id * 32'h1F123BB5) ^ (right_id * 32'h5BD1E995));
            pair_hash = mixed & (bucket_count_in - 1);
        end
    endfunction

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy             <= 1'b0;
            search_left_id   <= INVALID_ID;
            search_right_id  <= INVALID_ID;
            entry_idx        <= INVALID_PTR;
            bucket_count     <= 32'd0;
            entry_count      <= 32'd0;
            done             <= 1'b0;
            match_valid      <= 1'b0;
            merge_token_id   <= INVALID_ID;
            merge_score_rank <= INVALID_SCORE;
        end else begin
            done         <= 1'b0;
            bucket_count <= pair_meta[0];
            entry_count  <= pair_meta[1];

            if (start && !busy) begin
                search_left_id   <= left_token_id;
                search_right_id  <= right_token_id;
                match_valid      <= 1'b0;
                merge_token_id   <= INVALID_ID;
                merge_score_rank <= INVALID_SCORE;

                if ((pair_meta[0] == 0) || (pair_meta[1] == 0)) begin
                    done <= 1'b1;
                end else begin
                    entry_idx <= pair_bucket_head[pair_hash(left_token_id, right_token_id, pair_meta[0])];
                    busy      <= 1'b1;
                end
            end else if (busy) begin
                if ((entry_idx == INVALID_PTR) || (entry_idx >= entry_count)) begin
                    busy <= 1'b0;
                    done <= 1'b1;
                end else if ((pair_left_id[entry_idx] == search_left_id) &&
                             (pair_right_id[entry_idx] == search_right_id)) begin
                    busy             <= 1'b0;
                    done             <= 1'b1;
                    match_valid      <= 1'b1;
                    merge_token_id   <= pair_merged_id[entry_idx];
                    merge_score_rank <= pair_score_rank[entry_idx];
                end else begin
                    entry_idx <= pair_next[entry_idx];
                end
            end
        end
    end
endmodule
