// feed_parser.sv
// Byte-serial decoder for a simplified ITCH-style market-by-price feed.
//
// Message formats (big-endian, back-to-back, no padding):
//   'L' level update : type(1) side(1 'B'/'S') level(1, 0..3) price(4) qty(4)  = 11 bytes
//   'T' trade        : type(1) side(1 'B'/'S')            price(4) qty(4)      = 10 bytes
//
// Prices are integer ticks. qty == 0 on an 'L' message clears the level.
// Unknown type bytes raise parse_err for one cycle and are skipped, so the
// parser resyncs on the next valid type byte.
//
// Latency: decoded fields are registered and valid one cycle after the
// final byte of a message is accepted.

module feed_parser (
    input  logic        clk,
    input  logic        rst,
    input  logic        in_valid,
    input  logic [7:0]  in_data,

    output logic        msg_valid,
    output logic [7:0]  msg_type,
    output logic        msg_side,   // 1 = bid / buy aggressor
    output logic [1:0]  msg_level,
    output logic [31:0] msg_price,
    output logic [31:0] msg_qty,
    output logic        parse_err
);
    localparam logic [7:0] T_LEVEL = 8'h4C; // 'L'
    localparam logic [7:0] T_TRADE = 8'h54; // 'T'
    localparam logic [7:0] C_BID   = 8'h42; // 'B'

    logic        busy;
    logic [7:0]  typ;
    logic [3:0]  cnt;
    logic [71:0] sh;     // payload shift register (last 9 bytes)
    logic [3:0]  need;   // payload length - 1

    always_comb need = (typ == T_LEVEL) ? 4'd9 : 4'd8;

    always_ff @(posedge clk) begin
        msg_valid <= 1'b0;
        parse_err <= 1'b0;
        if (rst) begin
            busy <= 1'b0;
            cnt  <= '0;
            typ  <= '0;
        end else if (in_valid) begin
            if (!busy) begin
                if (in_data == T_LEVEL || in_data == T_TRADE) begin
                    typ  <= in_data;
                    busy <= 1'b1;
                    cnt  <= '0;
                end else begin
                    parse_err <= 1'b1;
                end
            end else begin
                sh <= {sh[63:0], in_data};
                if (cnt == need) begin
                    busy      <= 1'b0;
                    msg_valid <= 1'b1;
                    msg_type  <= typ;
                    if (typ == T_LEVEL) begin
                        msg_side  <= (sh[71:64] == C_BID);
                        msg_level <= sh[57:56];
                        msg_price <= sh[55:24];
                        msg_qty   <= {sh[23:0], in_data};
                    end else begin
                        msg_side  <= (sh[63:56] == C_BID);
                        msg_level <= 2'd0;
                        msg_price <= sh[55:24];
                        msg_qty   <= {sh[23:0], in_data};
                    end
                end else begin
                    cnt <= cnt + 4'd1;
                end
            end
        end
    end
endmodule
