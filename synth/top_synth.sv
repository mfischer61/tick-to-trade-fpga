// top_synth.sv
// Synthesis wrapper for timing/area numbers. Registers all I/O at the
// boundary and loads the wide config through a serial shift register so
// the design fits a real package. Monitoring counters are XOR-folded into
// one pin so synthesis cannot optimize them away.

module top_synth (
    input  logic       clk,
    input  logic       rst,
    input  logic       in_valid,
    input  logic [7:0] in_data,
    input  logic       cfg_sin,
    input  logic       cfg_shift,
    output logic       out_valid,
    output logic [7:0] out_data,
    output logic       out_last,
    output logic       mon
);
    // 2 + 32 + 32 + 32 + 16 + 1 = 115 config bits
    logic [114:0] cfg;
    logic         iv_q;
    logic [7:0]   id_q;
    logic         ov, ol;
    logic [7:0]   od;
    logic signed [31:0] position;
    logic [31:0] sent, dropped, rk, rq, rp, rr, pe, md;

    always_ff @(posedge clk) begin
        if (cfg_shift) cfg <= {cfg[113:0], cfg_sin};
        iv_q <= in_valid;
        id_q <= in_data;
        out_valid <= ov;
        out_data  <= od;
        out_last  <= ol;
        mon <= ^{position, sent, dropped, rk, rq, rp, rr, pe, md};
    end

    tick_to_trade u_dut (
        .clk(clk), .rst(rst),
        .in_valid(iv_q), .in_data(id_q),
        .cfg_imb_sh(cfg[114:113]), .cfg_clip(cfg[112:81]), .cfg_max_qty(cfg[80:49]),
        .cfg_max_pos(cfg[48:17]), .cfg_min_gap(cfg[16:1]), .cfg_kill(cfg[0]),
        .out_valid(ov), .out_data(od), .out_last(ol),
        .position(position), .orders_sent(sent), .orders_dropped(dropped),
        .rej_kill(rk), .rej_qty(rq), .rej_pos(rp), .rej_rate(rr),
        .parse_errs(pe), .msgs_decoded(md)
    );
endmodule
