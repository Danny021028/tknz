`timescale 1ns/1ps

(* keep_hierarchy = "yes" *)
module score_select_tree #(
    parameter int MAX_TOKENS = 512,
    parameter int SCORE_W    = 17
)(
    input  logic                         clk,
    input  logic                         rst_n,
    input  logic                         clear,

    input  logic                         load_en,
    input  logic [$clog2(MAX_TOKENS):0]  load_idx,
    input  logic [SCORE_W-1:0]           load_score,

    input  logic                         write_en,
    input  logic [$clog2(MAX_TOKENS):0]  write_idx,
    input  logic [SCORE_W-1:0]           write_score,

    input  logic                         inv_en,
    input  logic [$clog2(MAX_TOKENS):0]  inv_idx,

    output logic [SCORE_W-1:0]           best_score,
    output logic                         best_valid,
    output logic [$clog2(MAX_TOKENS):0]  best_idx
);

    localparam int PTR_W  = $clog2(MAX_TOKENS) + 1;
    localparam int LEVELS = $clog2(MAX_TOKENS);
    localparam logic [PTR_W-1:0] INVALID_PTR = PTR_W'(MAX_TOKENS);
    localparam logic [SCORE_W-1:0] INVALID_SCORE = {SCORE_W{1'b1}};

    logic [SCORE_W-1:0] score_reg [0:MAX_TOKENS-1];

    logic [PTR_W-1:0]   idx_tree   [0:LEVELS][0:MAX_TOKENS-1];
    logic [SCORE_W-1:0] score_tree [0:LEVELS][0:MAX_TOKENS-1];

    integer k;
    genvar leaf;
    genvar level;
    genvar node;

    generate
        for (leaf = 0; leaf < MAX_TOKENS; leaf = leaf + 1) begin : gen_leaf
            localparam logic [PTR_W-1:0] LEAF_IDX = leaf;

            assign idx_tree[0][leaf]   = LEAF_IDX;
            assign score_tree[0][leaf] = score_reg[leaf];
        end

        for (level = 0; level < LEVELS; level = level + 1) begin : gen_level
            localparam int NODE_COUNT = MAX_TOKENS >> (level + 1);

            for (node = 0; node < NODE_COUNT; node = node + 1) begin : gen_node
                score_compare #(
                    .SCORE_W(SCORE_W),
                    .PTR_W(PTR_W)
                ) u_cmp (
                    .a_idx(idx_tree[level][2*node]),
                    .a_score(score_tree[level][2*node]),
                    .b_idx(idx_tree[level][2*node+1]),
                    .b_score(score_tree[level][2*node+1]),
                    .y_idx(idx_tree[level+1][node]),
                    .y_score(score_tree[level+1][node])
                );
            end
        end
    endgenerate

    assign best_score = score_tree[LEVELS][0];
    assign best_valid = (best_score != INVALID_SCORE);
    assign best_idx   = idx_tree[LEVELS][0];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (k = 0; k < MAX_TOKENS; k = k + 1)
                score_reg[k] <= INVALID_SCORE;
        end else if (clear) begin
            for (k = 0; k < MAX_TOKENS; k = k + 1)
                score_reg[k] <= INVALID_SCORE;
        end else begin
            if (load_en && (load_idx != INVALID_PTR))
                score_reg[load_idx] <= load_score;

            if (write_en && (write_idx != INVALID_PTR))
                score_reg[write_idx] <= write_score;

            if (inv_en && (inv_idx != INVALID_PTR))
                score_reg[inv_idx] <= INVALID_SCORE;
        end
    end
endmodule

(* keep_hierarchy = "yes" *)
module score_compare #(
    parameter int SCORE_W = 17,
    parameter int PTR_W   = 10
)(
    input  logic [PTR_W-1:0]   a_idx,
    input  logic [SCORE_W-1:0] a_score,
    input  logic [PTR_W-1:0]   b_idx,
    input  logic [SCORE_W-1:0] b_score,
    output logic [PTR_W-1:0]   y_idx,
    output logic [SCORE_W-1:0] y_score
);

    always_comb begin
        if ((b_score < a_score) ||
            ((b_score == a_score) && (b_idx < a_idx))) begin
            y_idx   = b_idx;
            y_score = b_score;
        end else begin
            y_idx   = a_idx;
            y_score = a_score;
        end
    end
endmodule
