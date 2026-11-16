set script_dir [file dirname [file normalize [info script]]]
cd $script_dir

if {[file exists work]} {
    vdel -all
}
vlib work
vmap work work
vlog ../sv/lookup_roms.sv
vlog ../sv/lookup_token.sv
vlog ../sv/byte_token.sv
vlog ../sv/stream_fifo.sv
vlog ../sv/score_select_tree.sv
vlog ../sv/select_token.sv
vlog ../sv/merge_top.sv
vlog ../sv/pcre_stream_fifo.sv
vlog ../sv/special_stream.sv
vlog ../sv/whitespace_buffer.sv
vlog ../sv/normal_splitter.sv
vlog ../sv/pcre_top.sv
vlog ../sv/tknz_top.sv
vlog ../sv/tknz_tb.sv
vsim -voptargs=+acc tknz_tb

view wave

add wave sim:/tknz_tb/clk sim:/tknz_tb/rst_n
add wave sim:/tknz_tb/in_valid sim:/tknz_tb/in_ready sim:/tknz_tb/in_last
add wave -radix ascii sim:/tknz_tb/in_byte
add wave sim:/tknz_tb/out_valid sim:/tknz_tb/out_ready sim:/tknz_tb/out_last
add wave sim:/tknz_tb/out_piece_last sim:/tknz_tb/out_is_special
add wave -radix unsigned sim:/tknz_tb/out_token_id sim:/tknz_tb/out_token_len
run -all
quit
