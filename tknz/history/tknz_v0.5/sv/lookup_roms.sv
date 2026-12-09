`timescale 1ns/1ps

// Standalone table diagnostic: bucket head uses two banks; five entry ROMs and meta remain.
// External addresses/enables directly drive six independent synchronous ROMs.
// No lookup FSM, hash, comparison, arbitration, or reset.
module lookup_roms #(
    parameter MEM_DIR = "/home/fyz8583/ce590/tknz_v0.5/sim/"
)(
    input wire clk,
    input wire bucket_en,
    input wire entry_en,
    input wire [18:0] bucket_addr,
    input wire [18:0] entry_addr,
    output wire [31:0] bucket_head_q,
    output wire [31:0] next_q,
    output wire [31:0] left_q,
    output wire [31:0] right_q,
    output wire [31:0] merged_q,
    output wire [16:0] score_q,
    output wire [31:0] bucket_count,
    output wire [31:0] entry_count
);
    // Keep the two configuration words as constants, as in lookup_token.
    reg [31:0] pair_meta [0:1];
    initial $readmemh({MEM_DIR, "pair_meta.mem"}, pair_meta);
    assign bucket_count = pair_meta[0];
    assign entry_count = pair_meta[1];

    wire [31:0] bank0_q, bank1_q;
    reg bank_sel_q;

    lookup_roms_bucket_bank #(
        .INIT_FILE({MEM_DIR, "pair_bucket_head_bank0.mem"})
    ) u_bank0 (
        .clk(clk), .en(bucket_en && !bucket_addr[18]),
        .addr(bucket_addr[17:0]), .dout(bank0_q)
    );
    lookup_roms_bucket_bank #(
        .INIT_FILE({MEM_DIR, "pair_bucket_head_bank1.mem"})
    ) u_bank1 (
        .clk(clk), .en(bucket_en && bucket_addr[18]),
        .addr(bucket_addr[17:0]), .dout(bank1_q)
    );

    // Select the bank belonging to the registered read data, not current addr.
    always @(posedge clk) begin
        if (bucket_en)
            bank_sel_q <= bucket_addr[18];
    end
    assign bucket_head_q = bank_sel_q ? bank1_q : bank0_q;

    lookup_roms_next #(
        .INIT_FILE({MEM_DIR, "pair_next.mem"})
    ) u_next_rom (
        .clk(clk), .en(entry_en), .addr(entry_addr), .dout(next_q)
    );

    lookup_roms_left_id #(
        .INIT_FILE({MEM_DIR, "pair_left_id.mem"})
    ) u_left_id_rom (
        .clk(clk), .en(entry_en), .addr(entry_addr), .dout(left_q)
    );

    lookup_roms_right_id #(
        .INIT_FILE({MEM_DIR, "pair_right_id.mem"})
    ) u_right_id_rom (
        .clk(clk), .en(entry_en), .addr(entry_addr), .dout(right_q)
    );

    lookup_roms_merged_id #(
        .INIT_FILE({MEM_DIR, "pair_merged_id.mem"})
    ) u_merged_id_rom (
        .clk(clk), .en(entry_en), .addr(entry_addr), .dout(merged_q)
    );

    lookup_roms_score_rank #(
        .INIT_FILE({MEM_DIR, "pair_score_rank.mem"})
    ) u_score_rank_rom (
        .clk(clk), .en(entry_en), .addr(entry_addr), .dout(score_q)
    );

endmodule

module lookup_roms_bucket_bank #(
    parameter INIT_FILE = ""
)(
    input wire clk,
    input wire en,
    input wire [17:0] addr,
    output reg [31:0] dout /* synthesis syn_romstyle = "block_rom" */
) /* synthesis syn_hier = "hard" */;
    (* rom_style = "block" *)
    reg [31:0] mem [0:262143];
    initial $readmemh(INIT_FILE, mem);
    always @(posedge clk) begin
        if (en)
            dout <= mem[addr];
    end
endmodule

// Fixed 280147 x 32 ROM; only the initialization filename is parameterized.
module lookup_roms_next #(
    parameter INIT_FILE = ""
)(
    input wire clk,
    input wire en,
    input wire [18:0] addr,
    output reg [31:0] dout /* synthesis syn_romstyle = "block_rom" */
) /* synthesis syn_hier = "hard" */;
    (* rom_style = "block" *)
    reg [31:0] mem [0:280146];
    initial $readmemh(INIT_FILE, mem);
    always @(posedge clk) begin
        if (en)
            dout <= mem[addr];
    end
endmodule

// Fixed 280147 x 32 ROM; only the initialization filename is parameterized.
module lookup_roms_left_id #(
    parameter INIT_FILE = ""
)(
    input wire clk,
    input wire en,
    input wire [18:0] addr,
    output reg [31:0] dout /* synthesis syn_romstyle = "block_rom" */
) /* synthesis syn_hier = "hard" */;
    (* rom_style = "block" *)
    reg [31:0] mem [0:280146];
    initial $readmemh(INIT_FILE, mem);
    always @(posedge clk) begin
        if (en)
            dout <= mem[addr];
    end
endmodule

// Fixed 280147 x 32 ROM; only the initialization filename is parameterized.
module lookup_roms_right_id #(
    parameter INIT_FILE = ""
)(
    input wire clk,
    input wire en,
    input wire [18:0] addr,
    output reg [31:0] dout /* synthesis syn_romstyle = "block_rom" */
) /* synthesis syn_hier = "hard" */;
    (* rom_style = "block" *)
    reg [31:0] mem [0:280146];
    initial $readmemh(INIT_FILE, mem);
    always @(posedge clk) begin
        if (en)
            dout <= mem[addr];
    end
endmodule

// Fixed 280147 x 32 ROM; only the initialization filename is parameterized.
module lookup_roms_merged_id #(
    parameter INIT_FILE = ""
)(
    input wire clk,
    input wire en,
    input wire [18:0] addr,
    output reg [31:0] dout /* synthesis syn_romstyle = "block_rom" */
) /* synthesis syn_hier = "hard" */;
    (* rom_style = "block" *)
    reg [31:0] mem [0:280146];
    initial $readmemh(INIT_FILE, mem);
    always @(posedge clk) begin
        if (en)
            dout <= mem[addr];
    end
endmodule

// Fixed 280147 x 17 ROM; only the initialization filename is parameterized.
module lookup_roms_score_rank #(
    parameter INIT_FILE = ""
)(
    input wire clk,
    input wire en,
    input wire [18:0] addr,
    output reg [16:0] dout /* synthesis syn_romstyle = "block_rom" */
) /* synthesis syn_hier = "hard" */;
    (* rom_style = "block" *)
    reg [16:0] mem [0:280146];
    initial $readmemh(INIT_FILE, mem);
    always @(posedge clk) begin
        if (en)
            dout <= mem[addr];
    end
endmodule
