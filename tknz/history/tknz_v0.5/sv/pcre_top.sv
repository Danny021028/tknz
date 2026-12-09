`timescale 1ns/1ps

module pcre_top #(
    parameter int MAX_BYTES = 512,
    parameter int FIFO_DEPTH = 16
)(
    input  logic       clk,
    input  logic       rst_n,

    input  logic       in_valid,
    input  logic [7:0] in_byte,
    input  logic       in_last,
    output logic       in_ready,

    output logic       out_valid,
    input  logic       out_ready,
    output logic [7:0] out_byte,
    output logic       out_is_special,
    output logic [31:0] out_token_id,
    output logic       out_piece_last,
    output logic       out_text_last
);

    logic special_valid, special_ready, fifo_valid, fifo_ready;
    logic normal_valid, normal_ready;
    logic [9:0] special_data, fifo_data;
    logic [10:0] normal_data, output_data;
    special_stream u_special(
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_ready(in_ready),
        .in_byte(in_byte), .in_last(in_last), .out_valid(special_valid),
        .out_ready(special_ready), .out_data(special_data)
    );
    pcre_stream_fifo #(.WIDTH(10), .DEPTH(FIFO_DEPTH)) u_stage_fifo(
        .clk(clk), .rst_n(rst_n),
        .in_valid(special_valid), .in_ready(special_ready), .in_data(special_data),
        .out_valid(fifo_valid), .out_ready(fifo_ready), .out_data(fifo_data)
    );
    normal_splitter #(.MAX_BYTES(MAX_BYTES)) u_normal(
        .clk(clk), .rst_n(rst_n), .in_valid(fifo_valid), .in_ready(fifo_ready),
        .in_data(fifo_data), .out_valid(normal_valid), .out_ready(normal_ready),
        .out_data(normal_data)
    );
    pcre_stream_fifo #(.WIDTH(11), .DEPTH(FIFO_DEPTH)) u_output_fifo(
        .clk(clk), .rst_n(rst_n),
        .in_valid(normal_valid), .in_ready(normal_ready), .in_data(normal_data),
        .out_valid(out_valid), .out_ready(out_ready), .out_data(output_data)
    );
    // IDs 128000..128255 share the same upper 24 bits. Expand only at the boundary.
    assign {out_text_last, out_piece_last, out_is_special} = output_data[10:8];
    assign out_byte = out_is_special ? 8'd0 : output_data[7:0];
    assign out_token_id = out_is_special ? {24'd500, output_data[7:0]} : 32'hffffffff;
endmodule
