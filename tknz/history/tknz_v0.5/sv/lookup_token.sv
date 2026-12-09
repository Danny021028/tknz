
`timescale 1ns/1ps

module lookup_token #(
    parameter MAX_PAIR_BUCKETS = 524288,
    parameter MAX_PAIR_ENTRIES = 300000,
    parameter SCORE_W = 17,
    parameter MEM_DIR = "/home/fyz8583/ce590/tknz_v0.5/sim/"
)(
    input wire clk,
    input wire rst_n,
    input wire start,
    input wire [31:0] left_token_id,
    input wire [31:0] right_token_id,

    output reg done,
    output reg match_valid,
    output reg [31:0] merge_token_id,
    output reg [SCORE_W-1:0] merge_score_rank
);

    // Physical ROM dimensions are fixed to the validated table layout.
    // MAX_PAIR_* remain compatible upper bounds for existing callers.
    localparam BUCKET_ADDR_W = 19;
    localparam ENTRY_ADDR_W = 19;

    localparam [31:0] INVALID_ID  = 32'hffffffff;
    localparam [31:0] INVALID_PTR = 32'hffffffff;
    localparam [SCORE_W-1:0] INVALID_SCORE = {SCORE_W{1'b1}};

    // FSM states
    localparam [2:0]
        S_IDLE         = 3'd0,
        S_BUCKET_READ  = 3'd1,
        S_BUCKET_CHECK = 3'd2,
        S_ENTRY_READ   = 3'd3,
        S_ENTRY_CHECK  = 3'd4;

    reg [2:0] state;

    // Static metadata comes from the same storage module as the table data.
    wire [31:0] bucket_count_config;
    wire [31:0] entry_count_config;

    // Registered search inputs
    reg [31:0] search_left_id;
    reg [31:0] search_right_id;

    // ROM addresses
    reg [BUCKET_ADDR_W-1:0] bucket_addr;
    reg [ENTRY_ADDR_W-1:0] entry_addr;

    reg [31:0] entry_count;

    // Registered ROM outputs
    wire [31:0] bucket_head_q;
    wire [31:0] next_q;
    wire [31:0] left_q;
    wire [31:0] right_q;
    wire [31:0] merged_q;
    wire [16:0] score_q;

    // ROM read enables
    wire bucket_rd_en;
    wire entry_rd_en;

    assign bucket_rd_en = (state == S_BUCKET_READ);
    assign entry_rd_en  = (state == S_ENTRY_READ);

    // --------------------------------------------------
    // Hash function
    // --------------------------------------------------
    function [31:0] pair_hash;
        input [31:0] left_id;
        input [31:0] right_id;
        input [31:0] bucket_count_in;
        reg [31:0] mixed;
        begin
            mixed = ((left_id * 32'h1F123BB5) ^
                     (right_id * 32'h5BD1E995));
            pair_hash = mixed & (bucket_count_in - 1);
        end
    endfunction

    lookup_roms #(.MEM_DIR(MEM_DIR)) u_lookup_roms (
        .clk(clk),
        .bucket_en(bucket_rd_en), .entry_en(entry_rd_en),
        .bucket_addr(bucket_addr), .entry_addr(entry_addr),
        .bucket_head_q(bucket_head_q), .next_q(next_q),
        .left_q(left_q), .right_q(right_q),
        .merged_q(merged_q), .score_q(score_q),
        .bucket_count(bucket_count_config), .entry_count(entry_count_config)
    );

    // --------------------------------------------------
    // Request FSM
    // ROM outputs are consumed after their read edge.
    // --------------------------------------------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state            <= S_IDLE;
            search_left_id   <= INVALID_ID;
            search_right_id  <= INVALID_ID;
            bucket_addr      <= 0;
            entry_addr       <= 0;
            entry_count      <= 0;

            done             <= 0;
            match_valid      <= 0;
            merge_token_id   <= INVALID_ID;
            merge_score_rank <= INVALID_SCORE;
        end else begin
            done <= 0;

            case (state)

                S_IDLE: begin
                    if (start) begin
                        search_left_id  <= left_token_id;
                        search_right_id <= right_token_id;
                        entry_count     <= entry_count_config;

                        match_valid      <= 0;
                        merge_token_id   <= INVALID_ID;
                        merge_score_rank <= INVALID_SCORE;

                        if ((bucket_count_config == 0) ||
                            (entry_count_config == 0) ||
                            (bucket_count_config > MAX_PAIR_BUCKETS) ||
                            (entry_count_config > MAX_PAIR_ENTRIES) ||
                            (bucket_count_config > 32'd524288) ||
                            (entry_count_config > 32'd280147)) begin

                            done <= 1;
                        end else begin
                            bucket_addr <= pair_hash(
                                left_token_id,
                                right_token_id,
                                bucket_count_config
                            );

                            state <= S_BUCKET_READ;
                        end
                    end
                end

                // ROM reads bucket_head at this edge
                S_BUCKET_READ: begin
                    state <= S_BUCKET_CHECK;
                end

                // Check registered bucket output
                S_BUCKET_CHECK: begin
                    if ((bucket_head_q == INVALID_PTR) ||
                        (bucket_head_q >= entry_count)) begin

                        done  <= 1;
                        state <= S_IDLE;

                    end else begin
                        entry_addr <= bucket_head_q[ENTRY_ADDR_W-1:0];
                        state      <= S_ENTRY_READ;
                    end
                end

                // All five entry ROMs read at this edge
                S_ENTRY_READ: begin
                    state <= S_ENTRY_CHECK;
                end

                // Compare registered entry ROM outputs
                S_ENTRY_CHECK: begin
                    if ((left_q == search_left_id) &&
                        (right_q == search_right_id)) begin

                        match_valid      <= 1;
                        merge_token_id   <= merged_q;
                        merge_score_rank <= score_q;

                        done  <= 1;
                        state <= S_IDLE;

                    end else if ((next_q == INVALID_PTR) ||
                                 (next_q >= entry_count)) begin

                        done  <= 1;
                        state <= S_IDLE;

                    end else begin
                        entry_addr <= next_q[ENTRY_ADDR_W-1:0];
                        state      <= S_ENTRY_READ;
                    end
                end

                default: begin
                    state <= S_IDLE;
                end

            endcase
        end
    end

endmodule
