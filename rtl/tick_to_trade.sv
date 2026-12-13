// tick_to_trade.sv
// Top level: feed bytes in -> parse -> book -> strategy -> risk -> order bytes out.
// Every stage is a single registered cycle, so tick-to-trade latency is
// fixed and independent of book state or message mix.

module tick_to_trade (
    input  logic        clk,
    input  logic        rst,

    // market data in (byte stream)
    input  logic        in_valid,
    input  logic [7:0]  in_data,

    // config / control
    input  logic [1:0]  cfg_imb_sh,   // imbalance ratio = 2**cfg_imb_sh
    input  logic [31:0] cfg_clip,
    input  logic [31:0] cfg_max_qty,
    input  logic [31:0] cfg_max_pos,
    input  logic [15:0] cfg_min_gap,
    input  logic        cfg_kill,

    // order entry out (byte stream)
    output logic        out_valid,
    output logic [7:0]  out_data,
    output logic        out_last,

    // monitoring
    output logic signed [31:0] position,
    output logic [31:0] orders_sent,
    output logic [31:0] orders_dropped,
    output logic [31:0] rej_kill,
    output logic [31:0] rej_qty,
    output logic [31:0] rej_pos,
    output logic [31:0] rej_rate,
    output logic [31:0] parse_errs,
    output logic [31:0] msgs_decoded
);
    logic        msg_valid, msg_side, parse_err;
    logic [7:0]  msg_type;
    logic [1:0]  msg_level;
    logic [31:0] msg_price, msg_qty;

    logic        book_valid;
    logic [31:0] bb_px, bb_qty, ba_px, ba_qty;
    logic [35:0] bb_qty_x, ba_qty_x;
    logic [31:0] bb_px_p1;

    logic        sig_valid, sig_side, sig_ok_qty, sig_ok_pos;
    logic [32:0] head_long, head_short;
    logic [31:0] sig_px, sig_qty;

    logic        ord_valid, ord_side;
    logic [31:0] ord_px, ord_qty;

    feed_parser u_parser (
        .clk, .rst, .in_valid, .in_data,
        .msg_valid, .msg_type, .msg_side, .msg_level, .msg_price, .msg_qty,
        .parse_err
    );

    book u_book (
        .clk, .rst, .cfg_imb_sh,
        .msg_valid, .msg_type, .msg_side, .msg_level, .msg_price, .msg_qty,
        .book_valid, .bb_px, .bb_qty, .ba_px, .ba_qty, .bb_qty_x, .ba_qty_x, .bb_px_p1
    );

    strategy u_strategy (
        .clk, .rst, .cfg_clip, .cfg_max_qty, .head_long, .head_short,
        .book_valid, .bb_px, .bb_qty, .ba_px, .ba_qty, .bb_qty_x, .ba_qty_x, .bb_px_p1,
        .sig_valid, .sig_side, .sig_px, .sig_qty, .sig_ok_qty, .sig_ok_pos
    );

    risk_gate u_risk (
        .clk, .rst, .cfg_kill, .cfg_max_qty, .cfg_max_pos, .cfg_min_gap,
        .sig_valid, .sig_side, .sig_px, .sig_qty, .sig_ok_qty, .sig_ok_pos,
        .ord_valid, .ord_side, .ord_px, .ord_qty,
        .head_long, .head_short, .position, .rej_kill, .rej_qty, .rej_pos, .rej_rate
    );

    order_encoder u_enc (
        .clk, .rst, .ord_valid, .ord_side, .ord_px, .ord_qty,
        .out_valid, .out_data, .out_last, .orders_sent, .orders_dropped
    );

    always_ff @(posedge clk) begin
        if (rst) begin
            parse_errs   <= '0;
            msgs_decoded <= '0;
        end else begin
            if (parse_err) parse_errs   <= parse_errs + 1;
            if (msg_valid) msgs_decoded <= msgs_decoded + 1;
        end
    end
endmodule
