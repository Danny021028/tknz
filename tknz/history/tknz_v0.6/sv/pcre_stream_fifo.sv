`timescale 1ns/1ps

// Control from tknz_v0.3/sv/stream_fifo.sv; isolate storage writes for RAM inference.
module pcre_stream_fifo #(
    parameter int WIDTH = 64,
    parameter int DEPTH = 16
)(
    input  logic             clk,
    input  logic             rst_n,

    input  logic             in_valid,
    output logic             in_ready,
    input  logic [WIDTH-1:0] in_data,

    output logic             out_valid,
    input  logic             out_ready,
    output logic [WIDTH-1:0] out_data
);

    localparam int ADDR_W = (DEPTH <= 2) ? 1 : $clog2(DEPTH);
    localparam int COUNT_W = $clog2(DEPTH + 1);

    logic [WIDTH-1:0] mem [0:DEPTH-1];
    logic [ADDR_W-1:0] wr_ptr;
    logic [ADDR_W-1:0] rd_ptr;
    logic [COUNT_W-1:0] count;

    logic push;
    logic pop;

    assign in_ready  = (count < DEPTH);
    assign out_valid = (count != '0);
    assign out_data  = mem[rd_ptr];
    assign push      = in_valid && in_ready;
    assign pop       = out_valid && out_ready;

    function automatic [ADDR_W-1:0] ptr_next(input logic [ADDR_W-1:0] ptr);
        begin
            if (ptr == ADDR_W'(DEPTH - 1))
                ptr_next = '0;
            else
                ptr_next = ptr + 1'b1;
        end
    endfunction

    always_ff @(posedge clk)
        if (push) mem[wr_ptr] <= in_data;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_ptr <= '0;
            rd_ptr <= '0;
            count  <= '0;
        end else begin
            if (push) begin
                wr_ptr      <= ptr_next(wr_ptr);
            end

            if (pop)
                rd_ptr <= ptr_next(rd_ptr);

            unique case ({push, pop})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: count <= count;
            endcase
        end
    end
endmodule
