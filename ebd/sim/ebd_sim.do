set script_dir [file dirname [file normalize [info script]]]
cd $script_dir

if {[file exists work]} {
    vdel -all
}
vlib work
vmap work work
vlog ../sv/lookup_token.sv
vlog ../sv/stream_fifo.sv
vlog ../sv/score_select_tree.sv
vlog ../sv/byte_token.sv
vlog ../sv/select_token.sv
vlog ../sv/tknz_top.sv
vlog ../sv/ebd.sv
vlog ../sv/ebd_top.sv
vlog ../sv/ebd_tb.sv
vsim -voptargs=+acc ebd_tb
add wave -divider {tokenizer_results}
add wave /ebd_tb/dut/tok_str
add wave /ebd_tb/dut/tok_len
add wave /ebd_tb/dut/tok_id
add wave /ebd_tb/dut/tok_done
add wave -divider {similarity_results}
add wave /ebd_tb/dut/sim_left_token_id
add wave /ebd_tb/dut/sim_right_token_id
add wave /ebd_tb/dut/sim_bits
add wave -divider {tknz_top}
add wave /ebd_tb/dut/u_tknz_top/out_valid
add wave /ebd_tb/dut/u_tknz_top/out_last
add wave /ebd_tb/dut/u_tknz_top/out_token_len
add wave /ebd_tb/dut/u_tknz_top/out_token_id
add wave -divider {ebd_parallel64}
add wave /ebd_tb/dut/u_embedding_similarity/compute_busy
add wave /ebd_tb/dut/u_embedding_similarity/fifo_count
add wave /ebd_tb/dut/u_embedding_similarity/active_left_token_id
add wave /ebd_tb/dut/u_embedding_similarity/active_right_token_id
add wave /ebd_tb/dut/u_embedding_similarity/group_idx
add wave /ebd_tb/dut/u_embedding_similarity/group_sum_bits
add wave /ebd_tb/dut/u_embedding_similarity/accum_bits
TreeUpdate [SetDefaultTree]
WaveRestoreCursors {{Cursor 1} {0 ps} 0}
configure wave -namecolwidth 220
configure wave -valuecolwidth 110
configure wave -timelineunits ns
run -all
quit
