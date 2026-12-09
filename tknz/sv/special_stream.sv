`timescale 1ns/1ps

// Ordinary bytes pass through. Only an unconfirmed '<|...' candidate is stored.
module special_stream(
    input logic clk, rst_n,
    input logic in_valid,
    output logic in_ready,
    input logic [7:0] in_byte,
    input logic in_last,
    output logic out_valid,
    input logic out_ready,
    output logic [9:0] out_data
);
    typedef enum logic [1:0] {PASS, MATCH, REPLAY, SPECIAL} state_t;
    state_t state;
    logic [7:0] candidate [0:31];
    logic [5:0] used, replay_count, read_pos;
    logic restart_match, saved_last;
    logic good, complete;
    logic [31:0] token_id;
    logic [7:0] saved_id;
    logic take;
    logic write_en;
    logic [4:0] write_addr;
    logic [7:0] write_byte;
    assign write_en = (take && ((state == MATCH) || ((state == PASS) && (in_byte == "<")))) ||
                      ((state == REPLAY) && out_ready && restart_match &&
                       (read_pos + 1'b1 == replay_count));
    assign write_addr = (state == MATCH) ? used[4:0] : 5'd0;
    assign write_byte = (state == REPLAY) ? "<" : in_byte;
    always_ff @(posedge clk)
        if (write_en) candidate[write_addr] <= write_byte;
    special_token_matcher u_matcher(
        .clk(clk), .rst_n(rst_n),
        .clear(state != MATCH), .step(take && (state == MATCH)),
        .byte_in(in_byte), .good(good), .complete(complete), .token_id(token_id)
    );
    assign take = in_valid && in_ready;
    always_comb begin
        in_ready = 0;
        out_valid = 0;
        out_data = {in_last, 1'b0, in_byte};
        case (state)
            PASS: begin
                in_ready = rst_n && ((in_byte == "<") || out_ready);
                out_valid = rst_n && in_valid && (in_byte != "<");
            end
            MATCH: in_ready = rst_n;
            REPLAY: begin
                out_valid = rst_n;
                out_data = {saved_last && (read_pos + 1'b1 == replay_count),
                            1'b0, candidate[read_pos[4:0]]};
            end
            SPECIAL: begin
                out_valid = rst_n;
                out_data = {saved_last, 1'b1, saved_id};
            end
            default: ;
        endcase
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= PASS; used <= 0; replay_count <= 0; read_pos <= 0;
            restart_match <= 0; saved_last <= 0; saved_id <= 0;
        end else case (state)
            PASS: if (take && (in_byte == "<")) begin
                used <= 1;
                saved_last <= in_last; restart_match <= 0; read_pos <= 0;
                replay_count <= 1;
                state <= in_last ? REPLAY : MATCH;
            end
            MATCH: if (take) begin
                used <= used + 1'b1;
                saved_last <= in_last;
                if (complete) begin
                    saved_id <= token_id[7:0]; state <= SPECIAL;
                end else if (!good || in_last) begin
                    // A failed '<' can be the start of another candidate.
                    restart_match <= (in_byte == "<") && !in_last;
                    replay_count <= ((in_byte == "<") && !in_last) ? used : used + 1'b1;
                    read_pos <= 0; state <= REPLAY;
                end
            end
            REPLAY: if (out_ready) begin
                if (read_pos + 1'b1 == replay_count) begin
                    if (restart_match) begin
                        used <= 1; state <= MATCH;
                    end else state <= PASS;
                end else read_pos <= read_pos + 1'b1;
            end
            SPECIAL: if (out_ready) state <= PASS;
            default: state <= PASS;
        endcase
    end
endmodule

// One character comparison per accepted candidate byte; caller already held '<'.
module special_token_matcher(
    input logic clk, rst_n, clear, step,
    input logic [7:0] byte_in,
    output logic good, complete,
    output logic [31:0] token_id
);
    logic [4:0] index;
    logic [2:0] kind, selected_kind;
    logic [7:0] value, expected;
    logic [1:0] digits;
    logic closing, accept_kind;
    logic [11:0] next_value;
    logic [199:0] pattern;
    logic [4:0] length;
    // Choose among the fixed words as their shared prefix becomes unambiguous.
    always_comb begin
        selected_kind = kind;
        accept_kind = 1'b1;
        if (index == 2) begin
            case (byte_in)
                "b": selected_kind = 0;
                "e": selected_kind = 1;
                "s": selected_kind = 2;
                "r": selected_kind = 5;
                default: accept_kind = 1'b0;
            endcase
        end
        if ((index == 3) && (kind == 1) && (byte_in == "o"))
            selected_kind = 4;
        if ((index == 6) && (kind == 1) && (byte_in == "h"))
            selected_kind = 3;
        case (selected_kind)
            0: begin pattern = {"<|begin_of_text|>", 64'd0}; length = 17; end
            1: begin pattern = {"<|end_of_text|>", 80'd0}; length = 15; end
            2: begin pattern = {"<|start_header_id|>", 48'd0}; length = 19; end
            3: begin pattern = {"<|end_header_id|>", 64'd0}; length = 17; end
            4: begin pattern = {"<|eot_id|>", 120'd0}; length = 10; end
            default: begin pattern = "<|reserved_special_token_"; length = 25; end
        endcase
        expected = pattern[199 - 8*index -: 8];
        next_value = {1'b0, value, 3'b0} + {3'b0, value, 1'b0} +
                     {4'd0, byte_in} - 12'd48;
        good = accept_kind && (byte_in == expected);
        complete = good && (index + 1'b1 == length) && (selected_kind != 5);
        if ((kind == 5) && (index == 25)) begin
            good = 1'b0;
            if (closing) begin
                good = (byte_in == ">");
                complete = good;
            end else if (byte_in == "|") good = (digits != 0);
            else good = (byte_in >= "0") && (byte_in <= "9") &&
                        (digits < 3) && ((digits == 0) || (value != 0)) &&
                        (next_value <= 250);
        end
    end

    always_comb begin
        case (selected_kind)
            0: token_id = 128000;
            1: token_id = 128001;
            2: token_id = 128006;
            3: token_id = 128007;
            4: token_id = 128009;
            default: token_id = (value <= 3) ? 128002 + {24'd0, value} :
                                (value == 4) ? 128008 : 128005 + {24'd0, value};
        endcase
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            index <= 1; kind <= 0; value <= 0; digits <= 0; closing <= 0;
        end else if (clear) begin
            index <= 1; kind <= 0; value <= 0; digits <= 0; closing <= 0;
        end else if (step && good) begin
            kind <= selected_kind;
            if ((kind == 5) && (index == 25)) begin
                if (byte_in == "|") closing <= 1;
                else begin value <= next_value[7:0]; digits <= digits + 1'b1; end
            end else index <= index + 1'b1;
        end
    end
endmodule
