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
    input  logic [SCORE_W-1:0]      best_score,
    input  logic                    best_valid,
    input  logic [$clog2(MAX_TOKENS):0] best_idx,


    output logic        lookup_req_valid,
    input  logic        lookup_req_ready,
    output logic [31:0] lookup_req_left,
    output logic [31:0] lookup_req_right,
    input  logic        lookup_done,
    input  logic        lookup_match_valid,
    input  logic [SCORE_W-1:0] lookup_merge_score_rank,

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

    if (SCORE_W < 17) begin : gen_invalid_score_width
        initial $fatal(1, "SCORE_W must hold the full 17-bit merge token ID");
    end

    typedef enum logic [3:0] {
        S_LOAD,
        S_DECIDE,
        S_READ_SUCCESSOR,
        S_APPLY_MERGE,
        S_REPAIR_LEFT_ISSUE,
        S_REPAIR_LEFT_WAIT,
        S_REPAIR_PREV_ISSUE,
        S_REPAIR_PREV_WAIT,
        S_OUTPUT,
        S_CLEAR,
        S_USE_SELECTION
    } state_t;

    state_t state;

    logic [31:0] token_id [0:MAX_TOKENS-1];
    logic [LEN_W-1:0] span_len [0:MAX_TOKENS-1];
    logic [PTR_W-1:0] next_idx [0:MAX_TOKENS-1];
    logic [PTR_W-1:0] prev_idx [0:MAX_TOKENS-1];

    logic [PTR_W-1:0] load_idx;
    logic [PTR_W-1:0] live_count;
    logic best_valid_latched;
    logic [PTR_W-1:0] best_idx_latched;
    logic [PTR_W-1:0] right_idx_latched;
    logic [PTR_W-1:0] prev_idx_latched;
    logic [PTR_W-1:0] next2_idx_latched;
    logic [PTR_W-1:0] output_idx;

    logic [31:0] merged_token_id_latched;

    assign lookup_req_valid = ((state == S_REPAIR_LEFT_ISSUE) && (next2_idx_latched != INVALID_PTR)) ||
        ((state == S_REPAIR_PREV_ISSUE) && (prev_idx_latched != INVALID_PTR));
    always_comb begin
        lookup_req_left = INVALID_ID;
        lookup_req_right = INVALID_ID;
        if ((state == S_REPAIR_LEFT_ISSUE) && (next2_idx_latched != INVALID_PTR)) begin
            lookup_req_left = merged_token_id_latched;
            lookup_req_right = token_id[next2_idx_latched];
        end else if ((state == S_REPAIR_PREV_ISSUE) && (prev_idx_latched != INVALID_PTR)) begin
            lookup_req_left = token_id[prev_idx_latched];
            lookup_req_right = token_id[best_idx_latched];
        end
    end

    assign in_ready       = (state == S_LOAD) && (load_idx <= LAST_PTR);
    assign score_load_idx = load_idx;
    assign score_clear    = (state == S_CLEAR);

    always_comb begin
        score_write_en    = 1'b0;
        score_write_idx   = INVALID_PTR;
        score_write_rank  = INVALID_SCORE;
        score_inv_en      = 1'b0;
        score_inv_idx     = INVALID_PTR;

        if (state == S_APPLY_MERGE) begin
            score_inv_en  = 1'b1;
            score_inv_idx = right_idx_latched;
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
            best_valid_latched      <= 1'b0;
            best_idx_latched        <= INVALID_PTR;
            right_idx_latched       <= INVALID_PTR;
            prev_idx_latched        <= INVALID_PTR;
            next2_idx_latched       <= INVALID_PTR;
            output_idx              <= INVALID_PTR;
            merged_token_id_latched <= INVALID_ID;
            out_valid               <= 1'b0;
            out_last                <= 1'b0;
            out_token_len           <= 32'd0;
            out_token_id            <= INVALID_ID;
        end else begin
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
                    // The table generator guarantees that each valid score equals its merged ID.
                    best_idx_latched        <= best_idx;
                    best_valid_latched      <= best_valid;
                    merged_token_id_latched <= 32'(best_score);
                    state                   <= S_USE_SELECTION;
                end

                S_USE_SELECTION: begin
                    if ((live_count <= 1) || !best_valid_latched) begin
                        output_idx <= '0;
                        state      <= S_OUTPUT;
                    end else begin
                        right_idx_latched <= next_idx[best_idx_latched];
                        prev_idx_latched  <= prev_idx[best_idx_latched];
                        state             <= S_READ_SUCCESSOR;
                    end
                end

                S_READ_SUCCESSOR: begin
                    next2_idx_latched <= next_idx[right_idx_latched];
                    state <= S_APPLY_MERGE;
                end

                S_APPLY_MERGE: begin
                    token_id[best_idx_latched] <= merged_token_id_latched;
                    span_len[best_idx_latched] <=
                        span_len[best_idx_latched] + span_len[right_idx_latched];
                    next_idx[best_idx_latched] <= next2_idx_latched;
                    if (next2_idx_latched != INVALID_PTR)
                        prev_idx[next2_idx_latched] <= best_idx_latched;
                    live_count <= live_count - 1'b1;
                    state <= S_REPAIR_LEFT_ISSUE;
                end

                S_REPAIR_LEFT_ISSUE: begin
                    if (next2_idx_latched != INVALID_PTR) begin
                        if (lookup_req_ready) state <= S_REPAIR_LEFT_WAIT;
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
                        if (lookup_req_ready) state <= S_REPAIR_PREV_WAIT;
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
