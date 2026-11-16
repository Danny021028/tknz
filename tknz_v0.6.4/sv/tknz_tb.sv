`timescale 1ns/1ps

module tknz_tb;
    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    logic in_valid = 0, in_ready, in_last = 0;
    logic [7:0] in_byte = 0;
    logic out_valid, out_ready = 1, out_last, out_piece_last, out_is_special;
    logic [31:0] out_token_len, out_token_id;
    string input_str = "Hello  world! I'm testing 1234567.<|eot_id|>";
    localparam string BOS_TEXT = "<|begin_of_text|>";
    localparam string EOS_TEXT = "<|end_of_text|>";
    string text_file, out_s;
    int send_idx = 0, print_idx = 0, print_len;
    int frame_count = 0, cycle_count = 0;
    int fd, count, stall_period = 0, input_gap = 0, repeat_count = 1;
    logic held = 0, input_stalled = 0;
    logic [66:0] held_data;
    wire [66:0] output_data = {out_last, out_piece_last, out_is_special,
                              out_token_len, out_token_id};

    tknz_top dut (.*);

    initial begin
        if ($value$plusargs("TEXT=%s", input_str)) begin end
        if ($value$plusargs("FILE=%s", text_file)) begin
            fd = $fopen(text_file, "r");
            if (fd == 0) $fatal(1, "Cannot open input file");
            count = $fgets(input_str, fd);
            $fclose(fd);
            if (count == 0) $fatal(1, "Cannot read first line from input file: %s", text_file);
        end
        if ($value$plusargs("STALL=%d", stall_period)) begin end
        if ($value$plusargs("GAP=%d", input_gap)) begin end
        if (input_gap < 0 || input_gap == 1)
            $fatal(1, "GAP must be 0 or at least 2");
        if ($value$plusargs("REPEAT=%d", repeat_count)) begin end
        // Frame every input source before length checks and REPEAT playback.
        // Preserve an existing leading BOS or trailing EOS without duplicating it.
        if (input_str.len() < BOS_TEXT.len())
            input_str = {BOS_TEXT, input_str};
        else if (input_str.substr(0, BOS_TEXT.len()-1) != BOS_TEXT)
            input_str = {BOS_TEXT, input_str};
        if (input_str.len() < EOS_TEXT.len())
            input_str = {input_str, EOS_TEXT};
        else if (input_str.substr(input_str.len()-EOS_TEXT.len(),
                                  input_str.len()-1) != EOS_TEXT)
            input_str = {input_str, EOS_TEXT};
        if (input_str.len() > 512 || repeat_count < 1)
            $fatal(1, "Input including BOS/EOS must fit in 512 bytes; REPEAT must be positive");
        repeat (4) @(negedge clk);
        rst_n = 1;
    end

    always @(negedge clk) begin
        if (!input_stalled) begin
            in_valid = rst_n && send_idx < input_str.len() * repeat_count &&
                       (input_gap == 0 || cycle_count % input_gap != 0);
            in_byte = in_valid ? input_str[send_idx % input_str.len()] : 8'd0;
            in_last = in_valid && send_idx % input_str.len() == input_str.len()-1;
        end
        out_ready = stall_period == 0 || cycle_count % stall_period == 0;
    end

    always @(posedge clk) begin
        if (rst_n) begin
            cycle_count <= cycle_count + 1;
            input_stalled <= in_valid && !in_ready;
            if (in_valid && in_ready) send_idx <= send_idx + 1;
            if (held && (!out_valid || output_data !== held_data))
                $fatal(1, "Output changed while stalled");
            held <= out_valid && !out_ready;
            held_data <= output_data;
            if (out_valid && out_ready) begin
                print_len = int'(out_token_len);
                // Special outputs carry length zero; recover their text only in the TB.
                if (out_is_special) begin
                    print_len = 0;
                    while ((print_idx + print_len + 1 < input_str.len()) &&
                           (input_str.substr(print_idx + print_len,
                                             print_idx + print_len + 1) != "|>"))
                        print_len = print_len + 1;
                    if (print_idx + print_len + 1 >= input_str.len())
                        $fatal(1, "Cannot locate special-token text");
                    print_len = print_len + 2;
                end
                if (print_len < 1 || print_idx + print_len > input_str.len())
                    $fatal(1, "Invalid token text span");
                out_s = input_str.substr(print_idx, print_idx + print_len - 1);
                $display("%-24s: id=%-8d", out_s, out_token_id);
                print_idx <= out_last ? 0 : print_idx + print_len;
                if (out_last) begin
                    if (print_idx + print_len != input_str.len())
                        $fatal(1, "Token text does not cover the input");
                    frame_count <= frame_count + 1;
                    if (frame_count + 1 == repeat_count) begin
                        if (send_idx != input_str.len() * repeat_count)
                            $fatal(1, "Premature text end");
                        $finish;
                    end
                end
            end
            if (cycle_count > 2000000) $fatal(1, "Timeout");
        end
    end
endmodule
