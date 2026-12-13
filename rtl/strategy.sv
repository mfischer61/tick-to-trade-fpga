// strategy.sv
// Top-of-book imbalance taker. Evaluated on every book update, 1 cycle.
//
// When the spread is exactly one tick and one side of the touch is at least
// 2**cfg_imb_sh times larger than the other (power-of-two ratio: a shift,
// so no multiplier sits in the decision path), the price is likely to move toward
// the thin side. The strategy crosses the spread to take the thin side:
//   bid_qty >= ratio * ask_qty  -> BUY  at best ask
//   ask_qty >= ratio * bid_qty  -> SELL at best bid
// Clip size = min(displayed qty at the taken level, cfg_clip).
//
// Timing: the quantity and exposure compares for the risk gate are done
// here, in parallel with the clip mux, so the risk stage reduces to an AND.
// head_long/head_short come from the risk gate; this is safe because book
// updates (and so signals) are at least 10 cycles apart (shortest message
// is 10 bytes), so no accept can land in the same cycle as a compare.

module strategy (
    input  logic        clk,
    input  logic        rst,

    input  logic [31:0] cfg_clip,
    input  logic [31:0] cfg_max_qty,
    input  logic [32:0] head_long,
    input  logic [32:0] head_short,

    input  logic        book_valid,
    input  logic [31:0] bb_px,
    input  logic [31:0] bb_qty,
    input  logic [31:0] bb_px_p1,
    input  logic [31:0] ba_px,
    input  logic [31:0] ba_qty,
    input  logic [35:0] bb_qty_x,   // bb_qty << imb_sh (from book stage)
    input  logic [35:0] ba_qty_x,   // ba_qty << imb_sh

    output logic        sig_valid,
    output logic        sig_side,   // 1 = buy
    output logic [31:0] sig_px,
    output logic [31:0] sig_qty,
    output logic        sig_ok_qty,   // 0 < qty <= cfg_max_qty
    output logic        sig_ok_pos    // qty fits remaining exposure on that side
);
    logic        both;
    logic        tight;
    logic        want_buy, want_sell;
    logic        a_lt_clip, b_lt_clip;
    logic        okq_a, okq_b, okq_c;
    logic        okl_a, okl_c, oks_b, oks_c;

    always_comb begin
        both      = (bb_qty != 0) && (ba_qty != 0);
        tight     = both && (ba_px == bb_px_p1);
        want_buy  = tight && ({4'b0, bb_qty} >= ba_qty_x);
        want_sell = tight && ({4'b0, ba_qty} >= bb_qty_x);
        // compare both clip candidates in parallel, select afterwards
        a_lt_clip = (ba_qty < cfg_clip);
        b_lt_clip = (bb_qty < cfg_clip);
        okq_a = (ba_qty   != 0) && (ba_qty   <= cfg_max_qty);
        okq_b = (bb_qty   != 0) && (bb_qty   <= cfg_max_qty);
        okq_c = (cfg_clip != 0) && (cfg_clip <= cfg_max_qty);
        okl_a = ({1'b0, ba_qty}   <= head_long);
        okl_c = ({1'b0, cfg_clip} <= head_long);
        oks_b = ({1'b0, bb_qty}   <= head_short);
        oks_c = ({1'b0, cfg_clip} <= head_short);
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            sig_valid <= 1'b0;
            sig_side  <= 1'b0;
            sig_px    <= '0;
            sig_qty   <= '0;
            sig_ok_qty <= 1'b0;
            sig_ok_pos <= 1'b0;
        end else begin
            sig_valid <= book_valid && (want_buy || want_sell);
            if (want_buy) begin
                sig_side <= 1'b1;
                sig_px   <= ba_px;
                sig_qty  <= a_lt_clip ? ba_qty : cfg_clip;
                sig_ok_qty <= a_lt_clip ? okq_a : okq_c;
                sig_ok_pos <= a_lt_clip ? okl_a : okl_c;
            end else begin
                sig_side <= 1'b0;
                sig_px   <= bb_px;
                sig_qty  <= b_lt_clip ? bb_qty : cfg_clip;
                sig_ok_qty <= b_lt_clip ? okq_b : okq_c;
                sig_ok_pos <= b_lt_clip ? oks_b : oks_c;
            end
        end
    end
endmodule
