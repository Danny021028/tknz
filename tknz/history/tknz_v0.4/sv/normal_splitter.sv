`timescale 1ns/1ps

// Events: {text_last, is_special, byte_or_special_id_offset[7:0]}.
// Keep up to three events, like byte_token's current/next lookahead.
module normal_splitter #(parameter int MAX_BYTES = 512)(
    input logic clk, rst_n,
    input logic in_valid,
    output logic in_ready,
    input logic [9:0] in_data,
    output logic out_valid,
    input logic out_ready,
    output logic [10:0] out_data
);
    typedef enum logic [2:0] {START, PREFIX, LETTER, NUMBER, PUNCT, NEWLINES,
                              CONTRACTION, WHITESPACE} state_t;
    state_t state, prefix_mode, start_mode;
    logic [9:0] a, b, c;
    logic [1:0] count, number_count, remaining, contraction, ws_join;
    logic pop, fire, boundary_a, boundary_b, have_next, have_third, start_ready;
    logic la, da, na, sa, pa, fa, lb, db, nb, pb;
    logic [7:0] lower_b, lower_c;
    logic end_piece, continuation;
    logic ws_valid, ws_ready, ws_done, ws_last, ws_end, ws_input, ws_finish;
    logic [7:0] ws_byte;

    stream_lookahead u_lookahead(
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_ready(in_ready),
        .in_data(in_data), .pop(pop), .count(count), .first(a), .second(b), .third(c)
    );
    char_classifier ca(a[7:0], la, da, na, sa, pa, fa);
    char_classifier cb(.c(b[7:0]), .letter(lb), .digit(db), .newline(nb),
                       .space(), .punct(pb), .prefix());
    assign boundary_a = a[9] || ((count >= 2) && b[8]);
    assign boundary_b = b[9] || ((count == 3) && c[8]);
    assign have_next = (count >= 2) && !boundary_a;
    assign have_third = (count == 3) && have_next && !boundary_b;
    assign lower_b = b[7:0] | 8'h20;
    assign lower_c = c[7:0] | 8'h20;

    always_comb begin
        contraction = 0;
        start_mode = WHITESPACE;
        start_ready = (count != 0) && (boundary_a || (count >= 2) || la || da);
        if ((a[7:0] == "'") && have_next) begin
            case (lower_b)
                "s", "t", "m", "d": contraction = 2;
                "r", "v", "l": begin
                    if (!boundary_b && (count != 3)) start_ready = 0;
                    if (have_third && (((lower_b == "l") && (lower_c == "l")) ||
                        ((lower_b != "l") && (lower_c == "e")))) contraction = 3;
                end
                default: ;
            endcase
        end
        if (contraction != 0) start_mode = CONTRACTION;
        else if (la) start_mode = LETTER;
        else if (have_next && fa && lb) start_mode = PREFIX;
        else if (da) start_mode = NUMBER;
        else if (pa) start_mode = PUNCT;
        else if (have_next && (a[7:0] == " ") && pb) start_mode = PREFIX;
    end

    assign ws_input = (state == WHITESPACE) && (count != 0) && !a[8] && sa;
    assign ws_finish = (state == WHITESPACE) && (count != 0) && (a[8] || !sa);
    whitespace_buffer #(.MAX_BYTES(MAX_BYTES)) u_whitespace(
        .clk(clk), .rst_n(rst_n), .in_valid(ws_input), .in_ready(ws_ready),
        .in_byte(a[7:0]), .in_last(a[9]), .finish(ws_finish), .boundary(a[8]),
        .next_letter(la), .next_punct(pa), .out_valid(ws_valid),
        .out_ready(out_ready && (state == WHITESPACE)), .out_byte(ws_byte),
        .out_piece_last(ws_end), .out_text_last(ws_last), .done(ws_done), .join_mode(ws_join)
    );
    always_comb begin
        continuation = 0;
        case (state)
            LETTER: continuation = lb;
            NUMBER: continuation = db && (number_count < 3);
            PUNCT: continuation = pb || nb;
            NEWLINES: continuation = nb;
            default: ;
        endcase
        end_piece = boundary_a || !continuation;
        if (state == PREFIX) end_piece = 0;
        if (state == CONTRACTION) end_piece = (remaining == 1);
        out_valid = 0;
        out_data = {a[9], end_piece, a[8:0]};
        case (state)
            START: if ((count != 0) && a[8]) begin
                out_valid = rst_n; out_data = {a[9], 1'b1, a[8:0]};
            end
            WHITESPACE: begin
                out_valid = ws_valid;
                out_data = {ws_last, ws_end, 1'b0, ws_byte};
            end
            PREFIX, CONTRACTION: out_valid = rst_n && (count != 0);
            default: out_valid = rst_n && (count != 0) && (boundary_a || (count >= 2));
        endcase
        fire = out_valid && out_ready;
        pop = (state == WHITESPACE) ? (ws_input && ws_ready) : fire;
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= START; prefix_mode <= LETTER; number_count <= 1; remaining <= 0;
        end else begin
            case (state)
                START: if ((count != 0) && !a[8] && start_ready) begin
                    state <= start_mode; number_count <= 1; remaining <= contraction;
                    prefix_mode <= lb ? LETTER : PUNCT;
                end
                WHITESPACE: if (ws_done) begin
                    case (ws_join)
                        1: state <= LETTER;
                        2: state <= PUNCT;
                        default: state <= START;
                    endcase
                end
                default: if (fire) begin
                    if (end_piece) state <= START;
                    else case (state)
                        PREFIX: state <= prefix_mode;
                        NUMBER: number_count <= number_count + 1'b1;
                        PUNCT: if (nb) state <= NEWLINES;
                        CONTRACTION: remaining <= remaining - 1'b1;
                        default: ;
                    endcase
                end
            endcase
        end
    end
endmodule

module char_classifier (
    input logic [7:0] c,
    output logic letter, digit, newline, space, punct, prefix
);
    // Preserve the previous byte-based approximation; this is not Unicode UCP.
    assign letter = ((c >= "A") && (c <= "Z")) ||
                    ((c >= "a") && (c <= "z")) || c[7];
    assign digit = (c >= "0") && (c <= "9");
    assign newline = (c == 8'h0a) || (c == 8'h0d);
    assign space = (c == " ") || ((c >= 8'h09) && (c <= 8'h0d));
    assign punct = !letter && !digit && !space;
    assign prefix = !newline && !letter && !digit;
endmodule

// Three held events: byte_token's current/next convention plus contraction lookahead.
module stream_lookahead #(parameter int WIDTH = 10)(
    input logic clk, rst_n,
    input logic in_valid,
    output logic in_ready,
    input logic [WIDTH-1:0] in_data,
    input logic pop,
    output logic [1:0] count,
    output logic [WIDTH-1:0] first, second, third
);
    logic push;
    assign in_ready = rst_n && (count < 3);
    assign push = in_valid && in_ready;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            count <= 0; first <= 0; second <= 0; third <= 0;
        end else begin
            if (pop) begin first <= second; second <= third; end
            if (push) begin
                case (count - {1'b0, pop})
                    0: first <= in_data;
                    1: second <= in_data;
                    2: third <= in_data;
                    default: ;
                endcase
            end
            case ({push, pop})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: ;
            endcase
        end
    end
endmodule
