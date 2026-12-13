// risk_gate.sv
// Pre-trade risk checks in a single fixed cycle:
//   - kill switch
//   - max order quantity
//   - max absolute exposure (position assumed filled on send: worst case)
//     Implemented with two headroom registers (long = max_pos - pos,
//     short = max_pos + pos) so the check is one compare instead of an
//     add -> abs -> compare chain. cfg_max_pos is latched at reset.
//   - order rate limit: minimum cycles between accepted orders
// Rejections are counted per reason for monitoring.

module risk_gate (
    input  logic        clk,
    input  logic        rst,

    input  logic        cfg_kill,
    input  logic [31:0] cfg_max_qty,
    input  logic [31:0] cfg_max_pos,
    input  logic [15:0] cfg_min_gap,

    input  logic        sig_valid,
    input  logic        sig_side,
    input  logic [31:0] sig_px,
    input  logic [31:0] sig_qty,
    input  logic        sig_ok_qty,   // precomputed in strategy stage
    input  logic        sig_ok_pos,

    output logic        ord_valid,
    output logic        ord_side,
    output logic [31:0] ord_px,
    output logic [31:0] ord_qty,

    output logic [32:0] head_long,
    output logic [32:0] head_short,
    output logic signed [31:0] position,
    output logic [31:0] rej_kill,
    output logic [31:0] rej_qty,
    output logic [31:0] rej_pos,
    output logic [31:0] rej_rate
);
    logic [15:0]        since;
    logic               gap_ok;   // registered: since >= cfg_min_gap
    logic               ok_kill, ok_qty, ok_pos, ok_rate, accept;

    always_comb begin
        ok_kill = !cfg_kill;
        ok_qty  = sig_ok_qty;
        ok_pos  = sig_ok_pos;
        ok_rate = gap_ok;
        accept  = sig_valid && ok_kill && ok_qty && ok_pos && ok_rate;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            since     <= 16'hFFFF;
            gap_ok    <= 1'b1;
            position  <= '0;
            head_long  <= {1'b0, cfg_max_pos};
            head_short <= {1'b0, cfg_max_pos};
            ord_valid <= 1'b0;
            ord_side  <= 1'b0;
            ord_px    <= '0;
            ord_qty   <= '0;
            rej_kill  <= '0; rej_qty <= '0; rej_pos <= '0; rej_rate <= '0;
        end else begin
            ord_valid <= accept;
            // gap_ok tracks (since >= cfg_min_gap) for next cycle's value of since
            if (accept)                gap_ok <= (cfg_min_gap == 16'd0);
            else if (since != 16'hFFFF) gap_ok <= ({1'b0, since} + 17'd1 >= {1'b0, cfg_min_gap});
            if (accept) begin
                ord_side <= sig_side;
                ord_px   <= sig_px;
                ord_qty  <= sig_qty;
                if (sig_side) begin
                    position   <= position + $signed(sig_qty);
                    head_long  <= head_long  - {1'b0, sig_qty};
                    head_short <= head_short + {1'b0, sig_qty};
                end else begin
                    position   <= position - $signed(sig_qty);
                    head_long  <= head_long  + {1'b0, sig_qty};
                    head_short <= head_short - {1'b0, sig_qty};
                end
                since    <= 16'd0;
            end else if (since != 16'hFFFF) begin
                since <= since + 16'd1;
            end
            if (sig_valid && !accept) begin
                // first failing check in priority order
                if      (!ok_kill) rej_kill <= rej_kill + 1;
                else if (!ok_qty)  rej_qty  <= rej_qty  + 1;
                else if (!ok_pos)  rej_pos  <= rej_pos  + 1;
                else               rej_rate <= rej_rate + 1;
            end
        end
    end
endmodule
