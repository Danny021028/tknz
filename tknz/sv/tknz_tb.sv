`timescale 1ns/1ps

module tknz_tb;
    logic        clk;
    logic        rst_n;
    logic        in_valid;
    logic [7:0]  in_byte;
    logic        in_last;
    logic        in_ready;
    logic        out_valid;
    logic        out_last;
    logic [31:0] out_token_len;
    logic [31:0] out_token_id;

    string input_str;
    string out_s;
    int    send_idx;
    int    print_idx;
    logic [8*32-1:0] dbg_input_text;
    logic [8*32-1:0] dbg_output_text;
    logic [8*32-1:0] dbg_current_text;

    tknz_top dut (
        .clk(clk),
        .rst_n(rst_n),
        .in_valid(in_valid),
        .in_byte(in_byte),
        .in_last(in_last),
        .in_ready(in_ready),
        .out_valid(out_valid),
        .out_last(out_last),
        .out_token_len(out_token_len),
        .out_token_id(out_token_id)
    );

    always #5 clk = ~clk;

    function automatic [8*32-1:0] pack_span(input int start_idx, input int token_len);
        int i;
        begin
            pack_span = '0;
            for (i = 0; i < 32; i = i + 1) begin
                if ((i < token_len) && (start_idx + i < input_str.len()))
                    pack_span[8*(31-i) +: 8] = input_str[start_idx + i];
            end
        end
    endfunction

    function automatic int clamp_token_len(input int start_idx, input logic [31:0] token_len);
        int remain;
        begin
            remain = input_str.len() - start_idx;
            if (token_len < 1)
                clamp_token_len = 1;
            else if (token_len > 32)
                clamp_token_len = 32;
            else
                clamp_token_len = token_len;

            if (remain < clamp_token_len)
                clamp_token_len = remain;
            if (clamp_token_len < 0)
                clamp_token_len = 0;
        end
    endfunction

    function automatic [8*32-1:0] pack_current_pair;
        int left_idx;
        int right_idx;
        int token_len;
        begin
            pack_current_pair = '0;
            left_idx = dut.u_select_token.best_idx_latched;
            right_idx = dut.u_select_token.right_idx_latched;
            if ((left_idx >= 0) && (left_idx < 512) &&
                (right_idx >= 0) && (right_idx < 512)) begin
                token_len = dut.u_select_token.span_len[left_idx] +
                            dut.u_select_token.span_len[right_idx];
                pack_current_pair = pack_span(left_idx, clamp_token_len(left_idx, token_len));
            end
        end
    endfunction

    task automatic build_out_string(input int start_idx, input int token_len);
        int i;
        begin
            out_s = "";
            for (i = 0; i < token_len; i = i + 1)
                out_s = {out_s, input_str[start_idx + i]};
        end
    endtask

    always @(posedge clk) begin
        if (in_valid && in_ready)
            dbg_input_text <= {in_byte, {(8*31){1'b0}}};
        dbg_current_text <= pack_current_pair();

        if (out_valid) begin
            int token_len_i;
            token_len_i = clamp_token_len(print_idx, out_token_len);
            build_out_string(print_idx, token_len_i);
            dbg_output_text <= pack_span(print_idx, token_len_i);
            $display("%-24s: id=%-8d", out_s, out_token_id);
            print_idx <= print_idx + token_len_i;
        end else begin
            dbg_output_text <= '0;
        end

        if (out_last) begin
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
        clk       = 1'b0;
        rst_n     = 1'b0;
        in_valid  = 1'b0;
        in_byte   = 8'd0;
        in_last   = 1'b0;
        send_idx  = 0;
        print_idx = 0;

        input_str = "Hello World!";

        #20;
        rst_n = 1'b1;
    end
endmodule
