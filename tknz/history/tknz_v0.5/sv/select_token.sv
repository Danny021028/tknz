`timescale 1ns/1ps

module select_token #(
    parameter int MAX_TOKENS       = 512,
    parameter int MAX_PAIR_BUCKETS = 524288,
    parameter int MAX_PAIR_ENTRIES = 300000,
    parameter int SCORE_W          = 17,
    parameter int LEN_W            = 10
)(
    input  logic                    clk,
    input  logic                    rst_n,

    input  logic                    in_valid,
    output logic                    in_ready,
    input  logic [31:0]             in_token_id,
    input  logic                    in_last,

    output logic [$clog2(MAX_TOKENS):0] score_load_idx,
    output logic                    score_clear,
    output logic                    score_write_en,
    output logic [$clog2(MAX_TOKENS):0] score_write_idx,
    output logic [SCORE_W-1:0]      score_write_rank,
    output logic                    score_inv_en,
    output logic [$clog2(MAX_TOKENS):0] score_inv_idx,
    input  logic                    best_valid,
    input  logic [$clog2(MAX_TOKENS):0] best_idx,

    output logic                    out_valid,
    input  logic                    out_ready,
    output logic                    out_last,
    output logic [31:0]             out_token_len,
    output logic [31:0]             out_token_id
);

    localparam logic [31:0] INVALID_ID = 32'hFFFFFFFF;
    localparam int PTR_W = $clog2(MAX_TOKENS) + 1;
    localparam logic [PTR_W-1:0] INVALID_PTR = PTR_W'(MAX_TOKENS);
    localparam logic [PTR_W-1:0] LAST_PTR = PTR_W'(MAX_TOKENS - 1);
    localparam logic [SCORE_W-1:0] INVALID_SCORE = {SCORE_W{1'b1}};

    typedef enum logic [3:0] {
        S_LOAD,
        S_DECIDE,
        S_MERGE_ISSUE,
        S_MERGE_WAIT,
        S_REPAIR_LEFT_ISSUE,
        S_REPAIR_LEFT_WAIT,
        S_REPAIR_PREV_ISSUE,
        S_REPAIR_PREV_WAIT,
        S_OUTPUT,
        S_CLEAR
    } state_t;

    state_t state;

    logic [31:0] token_id [0:MAX_TOKENS-1];
    logic [LEN_W-1:0] span_len [0:MAX_TOKENS-1];
    logic [PTR_W-1:0] next_idx [0:MAX_TOKENS-1];
    logic [PTR_W-1:0] prev_idx [0:MAX_TOKENS-1];

    logic [PTR_W-1:0] load_idx;
    logic [PTR_W-1:0] live_count;
    logic [PTR_W-1:0] best_idx_latched;
    logic [PTR_W-1:0] right_idx_latched;
    logic [PTR_W-1:0] prev_idx_latched;
    logic [PTR_W-1:0] next2_idx_latched;
    logic [PTR_W-1:0] output_idx;

    logic [31:0] merged_token_id_latched;

    logic        lookup_start;
    logic        lookup_done;
    logic        lookup_match_valid;
    logic [31:0] lookup_left_token_id;
    logic [31:0] lookup_right_token_id;
    logic [31:0] lookup_merge_token_id;
    logic [SCORE_W-1:0] lookup_merge_score_rank;

    lookup_token #(
        .MAX_PAIR_BUCKETS(MAX_PAIR_BUCKETS),
        .MAX_PAIR_ENTRIES(MAX_PAIR_ENTRIES),
        .SCORE_W(SCORE_W)
    ) u_lookup_token (
        .clk(clk),
        .rst_n(rst_n),
        .start(lookup_start),
        .left_token_id(lookup_left_token_id),
        .right_token_id(lookup_right_token_id),
        .done(lookup_done),
        .match_valid(lookup_match_valid),
        .merge_token_id(lookup_merge_token_id),
        .merge_score_rank(lookup_merge_score_rank)
    );

    assign in_ready       = (state == S_LOAD) && (load_idx <= LAST_PTR);
    assign score_load_idx = load_idx;
    assign score_clear    = (state == S_CLEAR);

    always_comb begin
        score_write_en    = 1'b0;
        score_write_idx   = INVALID_PTR;
        score_write_rank  = INVALID_SCORE;
        score_inv_en      = 1'b0;
        score_inv_idx     = INVALID_PTR;

        if ((state == S_MERGE_WAIT) && lookup_done) begin
            score_inv_en  = 1'b1;
            score_inv_idx = lookup_match_valid ? right_idx_latched : best_idx_latched;
        end

        if ((state == S_REPAIR_LEFT_ISSUE) && (next2_idx_latched == INVALID_PTR)) begin
            score_inv_en  = 1'b1;
            score_inv_idx = best_idx_latched;
        end

        if (((state == S_REPAIR_LEFT_WAIT) || (state == S_REPAIR_PREV_WAIT)) && lookup_done) begin
            score_write_en    = 1'b1;
            score_write_idx   = (state == S_REPAIR_LEFT_WAIT) ? best_idx_latched : prev_idx_latched;
            score_write_rank  = lookup_match_valid ? lookup_merge_score_rank : INVALID_SCORE;
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state                   <= S_LOAD;
            load_idx                <= '0;
            live_count              <= '0;
            best_idx_latched        <= INVALID_PTR;
            right_idx_latched       <= INVALID_PTR;
            prev_idx_latched        <= INVALID_PTR;
            next2_idx_latched       <= INVALID_PTR;
            output_idx              <= INVALID_PTR;
            merged_token_id_latched <= INVALID_ID;
            lookup_start            <= 1'b0;
            lookup_left_token_id    <= INVALID_ID;
            lookup_right_token_id   <= INVALID_ID;
            out_valid               <= 1'b0;
            out_last                <= 1'b0;
            out_token_len           <= 32'd0;
            out_token_id            <= INVALID_ID;
        end else begin
            lookup_start <= 1'b0;
            if (out_valid && out_ready)
                out_valid <= 1'b0;

            case (state)
                S_LOAD: begin
                    if (in_valid && in_ready) begin
                        token_id[load_idx] <= in_token_id;
                        span_len[load_idx] <= LEN_W'(1);
                        prev_idx[load_idx] <= (load_idx == '0) ? INVALID_PTR : (load_idx - 1'b1);
                        next_idx[load_idx] <= in_last ? INVALID_PTR : (load_idx + 1'b1);
                        live_count         <= live_count + 1'b1;

                        if (in_last) begin
                            output_idx <= '0;
                            state      <= S_DECIDE;
                        end else begin
                            load_idx <= load_idx + 1'b1;
                        end
                    end
                end

                S_DECIDE: begin
                    if ((live_count <= 1) || !best_valid) begin
                        output_idx <= '0;
                        state      <= S_OUTPUT;
                    end else begin
                        best_idx_latched  <= best_idx;
                        right_idx_latched <= next_idx[best_idx];
                        prev_idx_latched  <= prev_idx[best_idx];
                        next2_idx_latched <= next_idx[next_idx[best_idx]];
                        lookup_left_token_id  <= token_id[best_idx];
                        lookup_right_token_id <= token_id[next_idx[best_idx]];
                        state <= S_MERGE_ISSUE;
                    end
                end

                S_MERGE_ISSUE: begin
                    lookup_start <= 1'b1;
                    state        <= S_MERGE_WAIT;
                end

                S_MERGE_WAIT: begin
                    if (lookup_done) begin
                        if (lookup_match_valid) begin
                            merged_token_id_latched <= lookup_merge_token_id;
                            token_id[best_idx_latched] <= lookup_merge_token_id;
                            span_len[best_idx_latched] <=
                                span_len[best_idx_latched] + span_len[right_idx_latched];
                            next_idx[best_idx_latched] <= next2_idx_latched;
                            if (next2_idx_latched != INVALID_PTR)
                                prev_idx[next2_idx_latched] <= best_idx_latched;
                            live_count <= live_count - 1'b1;
                            state <= S_REPAIR_LEFT_ISSUE;
                        end else begin
                            state <= S_DECIDE;
                        end
                    end
                end

                S_REPAIR_LEFT_ISSUE: begin
                    if (next2_idx_latched != INVALID_PTR) begin
                        lookup_left_token_id  <= merged_token_id_latched;
                        lookup_right_token_id <= token_id[next2_idx_latched];
                        lookup_start          <= 1'b1;
                        state                 <= S_REPAIR_LEFT_WAIT;
                    end else begin
                        state <= S_REPAIR_PREV_ISSUE;
                    end
                end

                S_REPAIR_LEFT_WAIT: begin
                    if (lookup_done)
                        state <= S_REPAIR_PREV_ISSUE;
                end

                S_REPAIR_PREV_ISSUE: begin
                    if (prev_idx_latched != INVALID_PTR) begin
                        lookup_left_token_id  <= token_id[prev_idx_latched];
                        lookup_right_token_id <= token_id[best_idx_latched];
                        lookup_start          <= 1'b1;
                        state                 <= S_REPAIR_PREV_WAIT;
                    end else begin
                        state <= S_DECIDE;
                    end
                end

                S_REPAIR_PREV_WAIT: begin
                    if (lookup_done)
                        state <= S_DECIDE;
                end

                S_OUTPUT: begin
                    if ((!out_valid || out_ready) && (output_idx != INVALID_PTR)) begin
                        out_valid      <= 1'b1;
                        out_last       <= (next_idx[output_idx] == INVALID_PTR);
                        out_token_len  <= {{(32-LEN_W){1'b0}}, span_len[output_idx]};
                        out_token_id   <= token_id[output_idx];
                        if (next_idx[output_idx] == INVALID_PTR)
                            state <= S_CLEAR;
                        else
                            output_idx <= next_idx[output_idx];
                    end else if (!out_valid || out_ready) begin
                        state <= S_CLEAR;
                    end
                end

                S_CLEAR: begin
                    if (!out_valid || out_ready) begin
                        load_idx                <= '0;
                        live_count              <= '0;
                        best_idx_latched        <= INVALID_PTR;
                        right_idx_latched       <= INVALID_PTR;
                        prev_idx_latched        <= INVALID_PTR;
                        next2_idx_latched       <= INVALID_PTR;
                        output_idx              <= INVALID_PTR;
                        merged_token_id_latched <= INVALID_ID;
                        state                   <= S_LOAD;
                    end
                end

                default: begin
                    state <= S_CLEAR;
                end
            endcase
        end
    end
endmodule
