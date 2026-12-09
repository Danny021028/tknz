`timescale 1ns/1ps

module tknz_top #(
    parameter MEM_DIR = "../sim/",
    parameter int MAX_TOKENS = 512,
    parameter int MAX_PAIR_ENTRIES = 280147,
    parameter int FIFO_DEPTH = 16,
    parameter int SCORE_W = 17
)(
    input logic clk, rst_n,
    input logic in_valid,
    input logic [7:0] in_byte,
    input logic in_last,
    output logic in_ready,
    output logic out_valid,
    input logic out_ready,
    output logic out_last,
    output logic out_piece_last,
    output logic out_is_special,
    output logic [31:0] out_token_len,
    output logic [31:0] out_token_id
);
    logic pcre_out_valid, pcre_out_ready, pcre_out_is_special, pcre_out_piece_last, pcre_out_text_last;
    logic [7:0] pcre_out_byte;
    logic [31:0] pcre_out_token_id;
    logic merge_in_valid, merge_in_ready;
    logic merge_out_valid, merge_out_ready, merge_out_last;
    logic [31:0] merge_out_token_len, merge_out_token_id;
    logic draining, final_piece;

    pcre_top #(.MAX_BYTES(MAX_TOKENS), .FIFO_DEPTH(FIFO_DEPTH)) u_pcre (
        .clk(clk), .rst_n(rst_n),
        .in_valid(in_valid), .in_ready(in_ready), .in_byte(in_byte), .in_last(in_last),
        .out_valid(pcre_out_valid), .out_ready(pcre_out_ready), .out_byte(pcre_out_byte),
        .out_is_special(pcre_out_is_special), .out_token_id(pcre_out_token_id),
        .out_piece_last(pcre_out_piece_last), .out_text_last(pcre_out_text_last)
    );

    merge_top #(
        .MEM_DIR(MEM_DIR),
        .MAX_TOKENS(MAX_TOKENS),
        .MAX_PAIR_ENTRIES(MAX_PAIR_ENTRIES), .FIFO_DEPTH(FIFO_DEPTH),
        .SCORE_W(SCORE_W)
    ) u_merge (
        .clk(clk), .rst_n(rst_n),
        .in_valid(merge_in_valid),
        .in_ready(merge_in_ready), .in_byte(pcre_out_byte), .in_last(pcre_out_piece_last),
        .out_valid(merge_out_valid), .out_ready(merge_out_ready), .out_last(merge_out_last),
        .out_token_len(merge_out_token_len), .out_token_id(merge_out_token_id)
    );

    // Drain each piece before bypassing a special token or starting the next piece.
    assign merge_in_valid = pcre_out_valid && !pcre_out_is_special && !draining;
    assign pcre_out_ready = !draining && (pcre_out_is_special ? out_ready : merge_in_ready);
    assign merge_out_ready = draining && out_ready;
    assign out_valid = draining ? merge_out_valid : (pcre_out_valid && pcre_out_is_special);
    assign out_is_special = !draining && pcre_out_is_special;
    assign out_token_id = draining ? merge_out_token_id : pcre_out_token_id;
    assign out_token_len = draining ? merge_out_token_len : 32'd0;
    assign out_piece_last = draining ? merge_out_last : 1'b1;
    assign out_last = draining ? (merge_out_last && final_piece) : pcre_out_text_last;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            draining <= 1'b0;
            final_piece <= 1'b0;
        end else begin
            if (pcre_out_valid && pcre_out_ready && !pcre_out_is_special && pcre_out_piece_last) begin
                draining <= 1'b1;
                final_piece <= pcre_out_text_last;
            end
            if (draining && merge_out_valid && merge_out_ready && merge_out_last)
                draining <= 1'b0;
        end
    end
endmodule
