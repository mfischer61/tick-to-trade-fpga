// order_encoder.sv
// Serializes accepted orders into a simplified OUCH-style "enter order"
// message, one byte per cycle:
//   'O'(1) token(4) side(1 'B'/'S') qty(4) price(4) = 14 bytes
// The first byte is driven the cycle after ord_valid. An order arriving
// while a message is still being sent is dropped and counted (the risk
// gate's rate limit is set so this never happens in normal operation).

module order_encoder (
    input  logic        clk,
    input  logic        rst,

    input  logic        ord_valid,
    input  logic        ord_side,
    input  logic [31:0] ord_px,
    input  logic [31:0] ord_qty,

    output logic        out_valid,
    output logic [7:0]  out_data,
    output logic        out_last,
    output logic [31:0] orders_sent,
    output logic [31:0] orders_dropped
);
    localparam int NBYTES = 14;

    logic [111:0] buffer;   // 14 bytes, MSB first
    logic [3:0]   idx;
    logic         busy;
    logic [31:0]  token;

    always_ff @(posedge clk) begin
        if (rst) begin
            busy  <= 1'b0;
            idx   <= '0;
            token <= 32'd1;
            out_valid <= 1'b0;
            out_last  <= 1'b0;
            out_data  <= '0;
            orders_sent    <= '0;
            orders_dropped <= '0;
        end else begin
            out_valid <= 1'b0;
            out_last  <= 1'b0;
            if (ord_valid && !busy) begin
                buffer <= {8'h4F, token, (ord_side ? 8'h42 : 8'h53), ord_qty, ord_px};
                // emit first byte ('O') immediately on the next edge
                out_valid <= 1'b1;
                out_data  <= 8'h4F;
                idx   <= 4'd1;
                busy  <= 1'b1;
                token <= token + 32'd1;
                orders_sent <= orders_sent + 1;
            end else begin
                if (ord_valid && busy) orders_dropped <= orders_dropped + 1;
                if (busy) begin
                    out_valid <= 1'b1;
                    out_data  <= buffer[111 - 8*idx -: 8];
                    out_last  <= (idx == NBYTES - 1);
                    if (idx == NBYTES - 1) begin
                        busy <= 1'b0;
                        idx  <= '0;
                    end else begin
                        idx <= idx + 4'd1;
                    end
                end
            end
        end
    end
endmodule
