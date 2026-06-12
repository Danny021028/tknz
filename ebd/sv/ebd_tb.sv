`timescale 1ns/1ps

module ebd_tb;

    logic        clk;
    logic        rst_n;
    logic        in_valid;
    logic [7:0]  in_byte;
    logic        in_last;
    logic        in_ready;
    logic        tok_valid;
    logic        tok_done;
    logic [8*512-1:0] tok_str;
    logic [31:0] tok_len;
    logic [31:0] tok_id;
    logic [31:0] tok_score_bits;
    logic        sim_valid;
    logic [31:0] sim_left_token_id;
    logic [31:0] sim_right_token_id;
    logic [31:0] sim_bits;
    logic        busy;

    string input_str;
    string out_s;
    string token_hist [0:255];
    logic [31:0] sim_hist [0:255];
    int    send_idx;
    int    print_idx;
    int    tok_count;
    int    sim_count;
    int    i;
    logic  tok_done_seen;

    ebd_top dut (
        .clk(clk),
        .rst_n(rst_n),
        .in_valid(in_valid),
        .in_byte(in_byte),
        .in_last(in_last),
        .in_ready(in_ready),
        .tok_valid(tok_valid),
        .tok_done(tok_done),
        .tok_str(tok_str),
        .tok_len(tok_len),
        .tok_id(tok_id),
        .tok_score_bits(tok_score_bits),
        .sim_valid(sim_valid),
        .sim_left_token_id(sim_left_token_id),
        .sim_right_token_id(sim_right_token_id),
        .sim_bits(sim_bits),
        .busy(busy)
    );

    always #5 clk = ~clk;

    function automatic int clamp_token_len(input int start_idx, input logic [31:0] token_len_in);
        int remain;
        begin
            remain = input_str.len() - start_idx;
            if (token_len_in < 1)
                clamp_token_len = 1;
            else if (token_len_in > 512)
                clamp_token_len = 512;
            else
                clamp_token_len = token_len_in;

            if (remain < clamp_token_len)
                clamp_token_len = remain;
            if (clamp_token_len < 0)
                clamp_token_len = 0;
        end
    endfunction

    task automatic build_out_string(input int start_idx, input int token_len_i);
        int i;
        begin
            out_s = "";
            for (i = 0; i < token_len_i; i = i + 1)
                out_s = {out_s, input_str[start_idx + i]};
        end
    endtask

    always @(posedge clk) begin
        if (tok_valid) begin
            int token_len_i;
            token_len_i = clamp_token_len(print_idx, tok_len);
            build_out_string(print_idx, token_len_i);
            token_hist[tok_count] = out_s;
            tok_count <= tok_count + 1;
            print_idx <= print_idx + token_len_i;
            $display("token=%s id=%0d", out_s, tok_id);
        end

        if (sim_valid) begin
            sim_hist[sim_count] <= sim_bits;
            sim_count <= sim_count + 1;
        end

        if (tok_done) begin
            tok_done_seen <= 1'b1;
        end

        if (tok_done_seen &&
            (tok_count > 0) &&
            (sim_count == tok_count - 1) &&
            !dut.u_embedding_similarity.compute_busy &&
            (dut.u_embedding_similarity.fifo_count == 0)) begin
            for (i = 0; i < sim_count; i = i + 1) begin
                $display("similarity(%s, %s) = %0.2f%%",
                         token_hist[i], token_hist[i+1],
                         $bitstoshortreal(sim_hist[i]) * 100.0);
            end
            #20;
            $finish;
        end
    end

    always @(negedge clk) begin
        if (rst_n && in_ready && (send_idx < input_str.len())) begin
            in_valid <= 1'b1;
            in_byte  <= input_str[send_idx];
            in_last  <= (send_idx + 1 == input_str.len());
            send_idx <= send_idx + 1;
        end else begin
            in_valid <= 1'b0;
            in_byte  <= 8'd0;
            in_last  <= 1'b0;
        end
    end

    initial begin
        clk      = 1'b0;
        rst_n    = 1'b0;
        in_valid = 1'b0;
        in_byte  = 8'd0;
        in_last  = 1'b0;
        send_idx = 0;
        print_idx = 0;
        tok_count = 0;
        sim_count = 0;
        tok_done_seen = 1'b0;
        for (i = 0; i < 256; i = i + 1) begin
            token_hist[i] = "";
            sim_hist[i] = 32'd0;
        end

        input_str = "king queen";

        #20;
        rst_n = 1'b1;
    end
endmodule
