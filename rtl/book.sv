// book.sv
// 4-level-per-side market-by-price book held in registers.
// Applies 'L' updates and publishes top of book one cycle later.
// Best bid/ask outputs are computed from next-state so the published
// top of book already reflects the update that triggered book_valid.

module book #(
    parameter int LEVELS = 4
) (
    input  logic        clk,
    input  logic        rst,
    input  logic [1:0]  cfg_imb_sh,   // imbalance ratio = 2**cfg_imb_sh

    input  logic        msg_valid,
    input  logic [7:0]  msg_type,
    input  logic        msg_side,
    input  logic [1:0]  msg_level,
    input  logic [31:0] msg_price,
    input  logic [31:0] msg_qty,

    output logic        book_valid,
    output logic [31:0] bb_px,
    output logic [31:0] bb_qty,
    output logic [31:0] ba_px,
    output logic [31:0] ba_qty,
    // qty << cfg_imb_sh, precomputed here so the strategy stage is a single compare
    output logic [31:0] bb_px_p1,   // best bid + 1 tick, so "1-tick spread" is an equality test
    output logic [35:0] bb_qty_x,
    output logic [35:0] ba_qty_x
);
    localparam logic [7:0] T_LEVEL = 8'h4C;

    logic [31:0] bpx [LEVELS];
    logic [31:0] bpx0_p1;          // bpx[0] + 1, maintained alongside bpx[0]
    logic [31:0] bqt [LEVELS];
    logic [31:0] apx [LEVELS];
    logic [31:0] aqt [LEVELS];
    logic [35:0] bqx [LEVELS];
    logic [35:0] aqx [LEVELS];
    logic [35:0] msg_qty_x;
    assign msg_qty_x = {4'b0, msg_qty} << cfg_imb_sh;

    logic upd;
    assign upd = msg_valid && (msg_type == T_LEVEL);

    integer i;
    always_ff @(posedge clk) begin
        if (rst) begin
            for (i = 0; i < LEVELS; i = i + 1) begin
                bpx[i] <= '0; bqt[i] <= '0; bqx[i] <= '0;
                apx[i] <= '0; aqt[i] <= '0; aqx[i] <= '0;
            end
            book_valid <= 1'b0;
            bb_px <= '0; bb_qty <= '0; ba_px <= '0; ba_qty <= '0;
            bb_qty_x <= '0; ba_qty_x <= '0;
            bb_px_p1 <= 32'd1; bpx0_p1 <= 32'd1;
        end else begin
            book_valid <= upd;
            if (upd) begin
                if (msg_side) begin
                    bpx[msg_level] <= msg_price;
                    if (msg_level == 2'd0) bpx0_p1 <= msg_price + 32'd1;
                    bqt[msg_level] <= msg_qty;
                    bqx[msg_level] <= msg_qty_x;
                end else begin
                    apx[msg_level] <= msg_price;
                    aqt[msg_level] <= msg_qty;
                    aqx[msg_level] <= msg_qty_x;
                end
            end
            // top of book from next state
            if (upd && msg_side && msg_level == 2'd0) begin
                bb_px <= msg_price; bb_qty <= msg_qty; bb_qty_x <= msg_qty_x;
                bb_px_p1 <= msg_price + 32'd1;
            end else begin
                bb_px <= bpx[0];    bb_qty <= bqt[0];  bb_qty_x <= bqx[0];
                bb_px_p1 <= bpx0_p1;
            end
            if (upd && !msg_side && msg_level == 2'd0) begin
                ba_px <= msg_price; ba_qty <= msg_qty; ba_qty_x <= msg_qty_x;
            end else begin
                ba_px <= apx[0];    ba_qty <= aqt[0];  ba_qty_x <= aqx[0];
            end
        end
    end
endmodule
