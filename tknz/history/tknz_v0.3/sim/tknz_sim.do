set script_dir [file dirname [file normalize [info script]]]
cd $script_dir

if {[file exists work]} {
    vdel -all
}
vlib work
vmap work work
vlog ../sv/lookup_token.sv
vlog ../sv/byte_token.sv
vlog ../sv/stream_fifo.sv
vlog ../sv/score_select_tree.sv
vlog ../sv/select_token.sv
vlog ../sv/tknz_top.sv
vlog ../sv/tknz_tb.sv
vsim -voptargs=+acc tknz_tb

view wave

add wave -radix ascii sim:/tknz_tb/dbg_input_text
add wave -radix ascii sim:/tknz_tb/dbg_output_text
add wave -radix ascii sim:/tknz_tb/dbg_current_text
run -all
quit
