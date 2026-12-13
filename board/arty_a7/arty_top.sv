// arty_top.sv - Digilent Arty A7-100T (XC7A100T-1CSG324C) wrapper.
//
// Feed bytes arrive over the on-board USB-UART, run through the same
// tick_to_trade core used in simulation, and order bytes go back out over
// the UART through a 1 KB FIFO. The host script (host/run_board.py) sends
// the synthetic feed, reads orders back, and checks them against the
// Python golden model.
//
//   BTN0 : reset         SW0  : kill switch
//   LED0 : heartbeat     LED1 : order sent (stretched)
//   LED2 : parse error   LED3 : TX FIFO overflow (sticky)

module arty_top #(
    parameter int CLKS_PER_BIT = 100      // 100 MHz / 1 Mbaud
) (
    input  logic       CLK100MHZ,
    input  logic [0:0] btn,
    input  logic [0:0] sw,
    input  logic       uart_txd_in,       // host -> FPGA
    output logic       uart_rxd_out,      // FPGA -> host
    output logic [3:0] led
);
    logic clk;
    assign clk = CLK100MHZ;

    // reset synchronizer
    logic [2:0] rst_sync;
    logic       rst;
    always_ff @(posedge clk) rst_sync <= {rst_sync[1:0], btn[0]};
    assign rst = rst_sync[2];

    logic [1:0] kill_sync;
    always_ff @(posedge clk) kill_sync <= {kill_sync[0], sw[0]};

    // UART in
    logic       rx_valid;
    logic [7:0] rx_data;
    uart_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_rx (
        .clk(clk), .rst(rst), .rx(uart_txd_in), .valid(rx_valid), .data(rx_data)
    );

    // core
    logic        out_valid, out_last;
    logic [7:0]  out_data;
    logic signed [31:0] position;
    logic [31:0] sent, dropped, rk, rq, rp, rr, pe, md;

    tick_to_trade u_core (
        .clk(clk), .rst(rst),
        .in_valid(rx_valid), .in_data(rx_data),
        .cfg_imb_sh(2'd2), .cfg_clip(32'd100), .cfg_max_qty(32'd100),
        .cfg_max_pos(32'd1000), .cfg_min_gap(16'd20), .cfg_kill(kill_sync[1]),
        .out_valid(out_valid), .out_data(out_data), .out_last(out_last),
        .position(position), .orders_sent(sent), .orders_dropped(dropped),
        .rej_kill(rk), .rej_qty(rq), .rej_pos(rp), .rej_rate(rr),
        .parse_errs(pe), .msgs_decoded(md)
    );

    // order bytes -> FIFO -> UART out
    logic       f_empty, f_full, tx_busy, tx_start;
    logic [7:0] f_data;
    logic       overflow;
    sync_fifo #(.W(8), .DEPTH_LOG2(10)) u_fifo (
        .clk(clk), .rst(rst), .wr(out_valid), .wdata(out_data),
        .rd(tx_start), .rdata(f_data), .empty(f_empty), .full(f_full)
    );
    assign tx_start = !f_empty && !tx_busy;
    uart_tx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_tx (
        .clk(clk), .rst(rst), .start(tx_start), .data(f_data),
        .busy(tx_busy), .tx(uart_rxd_out)
    );

    // LEDs
    logic [26:0] hb;
    logic [23:0] ord_stretch, err_stretch;
    always_ff @(posedge clk) begin
        if (rst) begin
            hb <= '0;
            overflow <= 1'b0; ord_stretch <= '0; err_stretch <= '0;
        end else begin
            hb <= hb + 1;
            if (out_valid && f_full) overflow <= 1'b1;
            ord_stretch <= out_last ? '1 : (ord_stretch != 0 ? ord_stretch - 1 : '0);
            err_stretch <= (pe != 0 && md == 0) ? '1 : (err_stretch != 0 ? err_stretch - 1 : '0);
        end
    end
    assign led = {overflow, err_stretch != 0, ord_stretch != 0, hb[26]};
endmodule
