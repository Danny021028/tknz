`timescale 1ns/1ps
module normal_splitter #(parameter int MAX_BYTES = 512)(
    input logic clk, rst_n,
    input logic in_valid,
    output logic in_ready,
    input logic [9:0] in_data, // text_last, is_special, payload
    output logic out_valid,
    input logic out_ready,
    output logic [10:0] out_data // text_last, piece_last, is_special, payload
);
    typedef enum logic [2:0] { // State names
        START, // Choose a piece type
        PREFIX, // Emit one leading byte
        LETTER, // Emit letters
        NUMBER, // Emit up to three digits
        PUNCT, // Emit punctuation and trailing newlines
        NEWLINES, // Emit trailing newlines only
        CONTRACTION, // Emit a matched contraction
        WHITESPACE // Use the whitespace buffer
    } state_t;
    state_t state, prefix_mode, start_mode; // Current state, prefix target, and rule result
    state_t state_next, prefix_mode_next; // Next register values
    logic [1:0] number_count_next, contraction_left_next; // Next counter values
    logic [9:0] current_event, next_event, third_event; // Three buffered input events
    logic [1:0] count, number_count, contraction_left, contraction_length, ws_join; // Buffer count, rule counters, and whitespace mode
    logic pop, output_fire, current_boundary, next_boundary, have_next, have_third, start_ready; // Handshake and lookahead flags
    logic current_letter, current_digit, current_newline; // Current byte classes
    logic current_space, current_punct, current_prefix; // More current byte classes
    logic next_letter, next_digit, next_newline, next_punct; // Next byte classes
    logic [7:0] next_lower, third_lower; // Case-folded lookahead bytes
    logic end_piece, continuation; // Piece boundary flags
    logic ws_valid, ws_ready, ws_done, ws_text_last, ws_piece_last, ws_in_valid, ws_finish; // Whitespace buffer signals
    logic [7:0] ws_byte; // Whitespace output byte

    always_ff @(posedge clk or negedge rst_n) begin // Update registers
        if (!rst_n) begin
            state        <= START;
            prefix_mode  <= LETTER;
            number_count <= 1;
            contraction_left <= 0;
        end else begin
            state        <= state_next;
            prefix_mode  <= prefix_mode_next;
            number_count <= number_count_next;
            contraction_left <= contraction_left_next;
        end
    end

    always_comb begin // Compute outputs and next values
        state_next        = state; // Hold unless changed below
        prefix_mode_next  = prefix_mode;
        number_count_next = number_count;
        contraction_left_next = contraction_left;

        current_boundary = current_event[9] || ((count >= 2) && next_event[8]); // Stop at text end or before a special token
        next_boundary = next_event[9] || ((count == 3) && third_event[8]);
        have_next = (count >= 2) && !current_boundary;
        have_third = (count == 3) && have_next && !next_boundary;
        next_lower = next_event[7:0] | 8'h20;
        third_lower = third_event[7:0] | 8'h20;

        contraction_length = 0; // No contraction by default
        start_mode = WHITESPACE; // Fallback rule
        start_ready = (count != 0) && (current_boundary || (count >= 2) || current_letter || current_digit);
        if ((current_event[7:0] == "'") && have_next) begin
            case (next_lower)
                "s", "t", "m", "d": contraction_length = 2;
                "r", "v", "l": begin
                    if (!next_boundary && (count != 3)) start_ready = 0; // Wait for the third event
                    if (have_third && (((next_lower == "l") && (third_lower == "l")) ||
                        ((next_lower != "l") && (third_lower == "e")))) contraction_length = 3;
                end
                default: ;
            endcase
        end
        if (contraction_length != 0) start_mode = CONTRACTION;
        else if (current_letter) start_mode = LETTER;
        else if (have_next && current_prefix && next_letter) start_mode = PREFIX;
        else if (current_digit) start_mode = NUMBER;
        else if (current_punct) start_mode = PUNCT;
        else if (have_next && (current_event[7:0] == " ") && next_punct) start_mode = PREFIX;

        ws_in_valid = (state == WHITESPACE) && (count != 0) && !current_event[8] && current_space; // Send whitespace to the buffer
        ws_finish = (state == WHITESPACE) && (count != 0) && (current_event[8] || !current_space); // End whitespace collection

        continuation = 0; // Check whether the piece continues
        case (state)
            LETTER: continuation = next_letter;
            NUMBER: continuation = next_digit && (number_count < 3);
            PUNCT: continuation = next_punct || next_newline;
            NEWLINES: continuation = next_newline;
            default: ;
        endcase
        end_piece = current_boundary || !continuation;
        if (state == PREFIX) end_piece = 0; // The prefix joins the following byte
        if (state == CONTRACTION) end_piece = (contraction_left == 1); // End on the last contraction byte
        out_valid = 0;
        out_data = {current_event[9], end_piece, current_event[8:0]};
        case (state)
            START: if ((count != 0) && current_event[8]) begin
                out_valid = rst_n;
                out_data = {current_event[9], 1'b1, current_event[8:0]};
            end
            WHITESPACE: begin
                out_valid = ws_valid;
                out_data = {ws_text_last, ws_piece_last, 1'b0, ws_byte};
            end
            PREFIX, CONTRACTION: out_valid = rst_n && (count != 0);
            default: out_valid = rst_n && (count != 0) && (current_boundary || (count >= 2));
        endcase
        output_fire = out_valid && out_ready; // Output accepted
        pop = (state == WHITESPACE) ? (ws_in_valid && ws_ready) : output_fire; // Consume one buffered event

        case (state)
            START: begin
                if ((count != 0) && !current_event[8] && start_ready) begin // Choose a rule without consuming the byte
                    state_next        = start_mode;
                    number_count_next = 1;
                    contraction_left_next = contraction_length;
                    prefix_mode_next  = next_letter ? LETTER : PUNCT;
                end
            end
            WHITESPACE: begin
                if (ws_done) begin // Resume after whitespace output
                    case (ws_join)
                        1: state_next = LETTER;
                        2: state_next = PUNCT;
                        default: state_next = START;
                    endcase
                end
            end
            default: begin
                if (output_fire) begin // Advance only after output acceptance
                    if (end_piece) begin
                        state_next = START;
                    end else begin
                        case (state)
                            PREFIX: state_next = prefix_mode;
                            NUMBER: number_count_next = number_count + 1'b1;
                            PUNCT: if (next_newline) state_next = NEWLINES;
                            CONTRACTION: contraction_left_next = contraction_left - 1'b1;
                            default: ;
                        endcase
                    end
                end
            end
        endcase
    end

    stream_lookahead u_lookahead( // Three-event buffer instance
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_ready(in_ready),
        .in_data(in_data), .pop(pop), .count(count), .first(current_event), .second(next_event), .third(third_event)
    );
    char_classifier u_current_classifier( // Current-byte classifier instance
        .c(current_event[7:0]),
        .letter(current_letter), .digit(current_digit),
        .newline(current_newline), .space(current_space),
        .punct(current_punct), .prefix(current_prefix)
    );
    char_classifier u_next_classifier(.c(next_event[7:0]), .letter(next_letter), .digit(next_digit), .newline(next_newline), // Next-byte classifier instance
                       .space(), .punct(next_punct), .prefix()
    );
    whitespace_buffer #(.MAX_BYTES(MAX_BYTES)) u_whitespace( // Whitespace buffer instance
        .clk(clk), .rst_n(rst_n), .in_valid(ws_in_valid), .in_ready(ws_ready),
        .in_byte(current_event[7:0]), .in_last(current_event[9]), .finish(ws_finish), .boundary(current_event[8]),
        .next_letter(current_letter), .next_punct(current_punct), .out_valid(ws_valid),
        .out_ready(out_ready && (state == WHITESPACE)), .out_byte(ws_byte),
        .out_piece_last(ws_piece_last), .out_text_last(ws_text_last), .done(ws_done), .join_mode(ws_join)
    );
endmodule

module char_classifier ( // Byte classification logic
    input logic [7:0] c,
    output logic letter, digit, newline, space, punct, prefix
    );
    assign letter = ((c >= "A") && (c <= "Z")) ||
                    ((c >= "a") && (c <= "z")) || c[7];
    assign digit = (c >= "0") && (c <= "9");
    assign newline = (c == 8'h0a) || (c == 8'h0d);
    assign space = (c == " ") || ((c >= 8'h09) && (c <= 8'h0d));
    assign punct = !letter && !digit && !space;
    assign prefix = !newline && !letter && !digit;
endmodule

module stream_lookahead #(parameter int WIDTH = 10)( // Three-event storage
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
    always_ff @(posedge clk or negedge rst_n) begin // Update registers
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
