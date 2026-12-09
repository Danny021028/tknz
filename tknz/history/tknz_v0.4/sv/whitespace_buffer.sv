`timescale 1ns/1ps

// Only whitespace runs need unbounded lookahead in the PCRE expression.
// MAX_BYTES retains the top-level frame-length contract, so a run always fits.
module whitespace_buffer #(parameter int MAX_BYTES = 512)(
    input logic clk, rst_n,
    input logic in_valid,
    output logic in_ready,
    input logic [7:0] in_byte,
    input logic in_last,
    input logic finish, boundary, next_letter, next_punct,
    output logic out_valid,
    input logic out_ready,
    output logic [7:0] out_byte,
    output logic out_piece_last, out_text_last, done,
    output logic [1:0] join_mode
);
    localparam int W = (MAX_BYTES < 3) ? 2 : $clog2(MAX_BYTES + 1);
    typedef enum logic [1:0] {COLLECT, REQUEST, WAIT_DATA, EMIT} state_t;
    state_t state;
    logic [W-1:0] used, last_nl, pos;
    logic [7:0] last_byte;
    logic terminal, eof, read_valid;
    logic newline;
    assign newline = (in_byte == 10) || (in_byte == 13);
    assign in_ready = rst_n && (state == COLLECT) && (used < W'(MAX_BYTES));
    text_buffer #(.MAX_BYTES(MAX_BYTES), .W(W)) u_ram(
        .clk(clk), .rst_n(rst_n), .wr_en(in_valid && in_ready),
        .wr_addr(used), .wr_data(in_byte), .rd_en(state == REQUEST),
        .rd_addr(pos), .rd_valid(read_valid), .rd_data(out_byte)
    );
    assign out_valid = rst_n && (state == EMIT);
    assign done = out_valid && out_ready && (pos + 1'b1 == used);
    assign out_text_last = eof && (pos + 1'b1 == used);
    assign out_piece_last = (pos + 1'b1 == last_nl) ||
                           (!terminal && (used - last_nl > W'(1)) &&
                            (pos + W'(2) == used)) ||
                           ((pos + 1'b1 == used) && (join_mode == 0));
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= COLLECT; used <= 0; last_nl <= 0; pos <= 0;
            last_byte <= 0; terminal <= 0; eof <= 0; join_mode <= 0;
        end else case (state)
            COLLECT: begin
                if (in_valid && in_ready) begin
                    used <= used + 1'b1; last_byte <= in_byte;
                    if (newline) last_nl <= used + 1'b1;
                    if (in_last) begin
                        terminal <= 1; eof <= 1; join_mode <= 0;
                        pos <= 0; state <= REQUEST;
                    end
                end else if (finish && (used != 0)) begin
                    terminal <= boundary; eof <= 0; pos <= 0; join_mode <= 0;
                    if (!boundary && (used > last_nl)) begin
                        if (next_letter) join_mode <= 1;
                        else if (next_punct && (last_byte == " ")) join_mode <= 2;
                    end
                    state <= REQUEST;
                end
            end
            REQUEST: state <= WAIT_DATA;
            WAIT_DATA: if (read_valid) state <= EMIT;
            EMIT: if (out_ready) begin
                if (pos + 1'b1 == used) begin
                    used <= 0; last_nl <= 0; state <= COLLECT;
                end else begin pos <= pos + 1'b1; state <= REQUEST; end
            end
            default: state <= COLLECT;
        endcase
    end
endmodule

// One synchronous read port and one write port. No reset on the memory/data.
module text_buffer #(
    parameter int MAX_BYTES = 512,
    parameter int W = (MAX_BYTES < 3) ? 2 : $clog2(MAX_BYTES + 1)
)(
    input logic clk, rst_n,
    input logic wr_en,
    input logic [W-1:0] wr_addr,
    input logic [7:0] wr_data,
    input logic rd_en,
    input logic [W-1:0] rd_addr,
    output logic rd_valid,
    output logic [7:0] rd_data
);
    localparam int AW = (MAX_BYTES > 1) ? $clog2(MAX_BYTES) : 1;
    logic [7:0] mem [0:MAX_BYTES-1];
    always_ff @(posedge clk) begin
        if (wr_en) mem[wr_addr[AW-1:0]] <= wr_data;
        if (rd_en) rd_data <= mem[rd_addr[AW-1:0]];
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) rd_valid <= 1'b0;
        else rd_valid <= rd_en;
endmodule
