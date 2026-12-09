`timescale 1ns/1ps

// Rows are sorted by right token ID. One probe reads two adjacent entries.
module lookup_token #(
    parameter MAX_PAIR_ENTRIES = 280147,
    parameter SCORE_W = 17,
    parameter MEM_DIR = "../sim/"
)(
    input wire clk, rst_n, start,
    input wire [31:0] left_token_id, right_token_id,
    output reg done, match_valid,
    output reg [SCORE_W-1:0] merge_score_rank
);
    localparam integer VOCAB_SIZE = 128256;
    localparam integer PAIR_COUNT = 280147;
    localparam integer ENTRY_BASE = 42753; // ceil((VOCAB_SIZE + 1) / 3)
    localparam integer ROM_WORDS = 182827; // ENTRY_BASE + ceil(PAIR_COUNT / 2)
    localparam integer TOKEN_ID_W = 17;
    localparam integer OFFSET_W = 19;
    localparam integer ENTRY_W = 2 * TOKEN_ID_W;
    localparam integer ROM_W = 2 * ENTRY_W;
    localparam integer OFFSETS_PER_WORD = 3;
    localparam integer ROM_ADDR_W = $clog2(ROM_WORDS);
    localparam integer DIR_ADDR_W = $clog2(ENTRY_BASE);

    typedef enum logic [1:0] {IDLE, DIRECTORY, DIRECTORY_NEXT, PROBE} state_t;
    state_t state;
    reg [TOKEN_ID_W-1:0] target_right_id;
    reg [1:0] dir_slot;
    reg [DIR_ADDR_W-1:0] dir_word_addr;
    reg [OFFSET_W-1:0] saved_row_begin, search_begin, search_end, probe_base;
    reg [ROM_W-1:0] rom_data;
    reg rom_rd_en;
    reg [ROM_ADDR_W-1:0] rom_addr;

    // Directory word, low to high: three OFFSET_W-bit offsets, then padding.
    // Entry word, low to high: {right ID, merged ID} for even and odd entries.
    (* rom_style = "block" *) reg [ROM_W-1:0] mem [0:ROM_WORDS-1];
    initial $readmemh({MEM_DIR, "vocab.mem"}, mem);

    always @(posedge clk) begin
        if (rom_rd_en)
            rom_data <= mem[rom_addr];
    end

    wire valid_input = left_token_id < VOCAB_SIZE && right_token_id < VOCAB_SIZE
                       && MAX_PAIR_ENTRIES >= PAIR_COUNT;
    wire [OFFSET_W-1:0] row_begin = state == DIRECTORY_NEXT ? saved_row_begin :
        dir_slot == 0 ? rom_data[0 +: OFFSET_W] : rom_data[OFFSET_W +: OFFSET_W];
    wire [OFFSET_W-1:0] row_end = state == DIRECTORY_NEXT ? rom_data[0 +: OFFSET_W] :
        dir_slot == 0 ? rom_data[OFFSET_W +: OFFSET_W] : rom_data[2*OFFSET_W +: OFFSET_W];
    wire split_dir = state == DIRECTORY && dir_slot == 2'(OFFSETS_PER_WORD - 1);

    // Search bounds use global entry indices, not ROM word addresses: [begin, end).
    wire even_valid = probe_base >= search_begin;
    wire odd_valid = probe_base + OFFSET_W'(1) < search_end;
    wire [TOKEN_ID_W-1:0] even_key = rom_data[TOKEN_ID_W +: TOKEN_ID_W];
    wire [TOKEN_ID_W-1:0] odd_key = rom_data[ENTRY_W+TOKEN_ID_W +: TOKEN_ID_W];
    wire even_hit = even_valid && target_right_id == even_key;
    wire odd_hit = odd_valid && target_right_id == odd_key;
    wire [TOKEN_ID_W-1:0] result_id = even_hit ? rom_data[0 +: TOKEN_ID_W] :
        rom_data[ENTRY_W +: TOKEN_ID_W];

    // On a miss only entries strictly before or after the probed word survive.
    wire go_left = even_valid && target_right_id < even_key;
    wire go_right = odd_valid && target_right_id > odd_key;
    wire [OFFSET_W-1:0] next_begin = state != PROBE ? row_begin :
        go_right ? probe_base + OFFSET_W'(2) : search_begin;
    wire [OFFSET_W-1:0] next_end = state != PROBE ? row_end :
        go_left ? probe_base : search_end;
    wire possible = state != PROBE || go_left || go_right;
    wire search_more = possible && next_begin < next_end;
    wire [OFFSET_W:0] bounds_sum = {1'b0,next_begin} + {1'b0,next_end};
    // Each word holds two entries: floor(midpoint / 2) = floor(sum / 4).
    wire [ROM_ADDR_W-1:0] next_word = bounds_sum[OFFSET_W:2];

    always_comb begin
        rom_rd_en = 0;
        rom_addr = 0;
        case (state)
            IDLE: begin
                rom_rd_en = start && valid_input;
                rom_addr = ROM_ADDR_W'(left_token_id[TOKEN_ID_W-1:0] /
                                      TOKEN_ID_W'(OFFSETS_PER_WORD));
            end
            DIRECTORY, DIRECTORY_NEXT: begin
                if (split_dir) begin
                    rom_rd_en = 1;
                    rom_addr = ROM_ADDR_W'(dir_word_addr) + ROM_ADDR_W'(1);
                end else if (search_more) begin
                    rom_rd_en = 1;
                    rom_addr = ROM_ADDR_W'(ENTRY_BASE) + next_word;
                end
            end
            PROBE: begin
                if (search_more && !(even_hit || odd_hit)) begin
                    rom_rd_en = 1;
                    rom_addr = ROM_ADDR_W'(ENTRY_BASE) + next_word;
                end
            end
            default: ;
        endcase
    end

    // Consume the current result and launch the next synchronous read together.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            done <= 0;
            match_valid <= 0;
            merge_score_rank <= '1;
            target_right_id <= 0;
            dir_slot <= 0;
            dir_word_addr <= 0;
            saved_row_begin <= 0;
            search_begin <= 0;
            search_end <= 0;
            probe_base <= 0;
        end else begin
            done <= 0;
            case (state)
                IDLE: begin
                    if (start) begin
                        match_valid <= 0;
                        merge_score_rank <= '1;
                        if (!valid_input) begin
                            done <= 1;
                        end else begin
                            target_right_id <= right_token_id[TOKEN_ID_W-1:0];
                            dir_slot <= 2'(left_token_id[TOKEN_ID_W-1:0] %
                                           TOKEN_ID_W'(OFFSETS_PER_WORD));
                            dir_word_addr <= rom_addr[DIR_ADDR_W-1:0];
                            state <= DIRECTORY;
                        end
                    end
                end
                DIRECTORY, DIRECTORY_NEXT: begin
                    if (split_dir) begin
                        saved_row_begin <= rom_data[2*OFFSET_W +: OFFSET_W];
                        state <= DIRECTORY_NEXT;
                    end else if (search_more) begin
                        search_begin <= next_begin;
                        search_end <= next_end;
                        probe_base <= {next_word,1'b0};
                        state <= PROBE;
                    end else begin
                        done <= 1;
                        state <= IDLE;
                    end
                end
                PROBE: begin
                    if (even_hit || odd_hit) begin
                        match_valid <= 1;
                        merge_score_rank <= SCORE_W'(result_id);
                        done <= 1;
                        state <= IDLE;
                    end else if (search_more) begin
                        search_begin <= next_begin;
                        search_end <= next_end;
                        probe_base <= {next_word,1'b0};
                    end else begin
                        done <= 1;
                        state <= IDLE;
                    end
                end
                default: state <= IDLE;
            endcase
        end
    end
endmodule
