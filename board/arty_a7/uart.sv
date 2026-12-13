// uart.sv - 8N1 UART receiver and transmitter, CLKS_PER_BIT cycles per bit.

module uart_rx #(
    parameter int CLKS_PER_BIT = 100
) (
    input  logic       clk,
    input  logic       rst,
    input  logic       rx,
    output logic       valid,
    output logic [7:0] data
);
    logic [1:0]  sync;
    logic [15:0] cnt;
    logic [3:0]  bitn;
    logic [7:0]  sh;
    typedef enum logic [1:0] {IDLE, START, DATA, STOP} st_t;
    st_t st;

    always_ff @(posedge clk) begin
        sync  <= {sync[0], rx};
        valid <= 1'b0;
        if (rst) begin
            st <= IDLE; cnt <= '0; bitn <= '0; sync <= 2'b11;
        end else begin
            case (st)
                IDLE:  if (!sync[1]) begin st <= START; cnt <= '0; end
                START: if (cnt == CLKS_PER_BIT/2 - 1) begin
                           cnt <= '0;
                           st  <= sync[1] ? IDLE : DATA;   // false start
                           bitn <= '0;
                       end else cnt <= cnt + 1;
                DATA:  if (cnt == CLKS_PER_BIT - 1) begin
                           cnt <= '0;
                           sh  <= {sync[1], sh[7:1]};
                           if (bitn == 4'd7) st <= STOP; else bitn <= bitn + 1;
                       end else cnt <= cnt + 1;
                STOP:  if (cnt == CLKS_PER_BIT - 1) begin
                           cnt <= '0; st <= IDLE;
                           if (sync[1]) begin valid <= 1'b1; data <= sh; end
                       end else cnt <= cnt + 1;
            endcase
        end
    end
endmodule

module uart_tx #(
    parameter int CLKS_PER_BIT = 100
) (
    input  logic       clk,
    input  logic       rst,
    input  logic       start,
    input  logic [7:0] data,
    output logic       busy,
    output logic       tx
);
    logic [15:0] cnt;
    logic [3:0]  bitn;
    logic [9:0]  frame;

    always_ff @(posedge clk) begin
        if (rst) begin
            busy <= 1'b0; tx <= 1'b1; cnt <= '0; bitn <= '0;
        end else if (!busy) begin
            tx <= 1'b1;
            if (start) begin
                frame <= {1'b1, data, 1'b0};
                busy  <= 1'b1; cnt <= '0; bitn <= '0;
            end
        end else begin
            tx <= frame[bitn];
            if (cnt == CLKS_PER_BIT - 1) begin
                cnt <= '0;
                if (bitn == 4'd9) busy <= 1'b0; else bitn <= bitn + 1;
            end else cnt <= cnt + 1;
        end
    end
endmodule

// Simple synchronous FIFO (infers BRAM/LUTRAM).
module sync_fifo #(
    parameter int W = 8,
    parameter int DEPTH_LOG2 = 10
) (
    input  logic         clk,
    input  logic         rst,
    input  logic         wr,
    input  logic [W-1:0] wdata,
    input  logic         rd,
    output logic [W-1:0] rdata,
    output logic         empty,
    output logic         full
);
    logic [W-1:0] mem [1 << DEPTH_LOG2];
    logic [DEPTH_LOG2:0] wp, rp;
    assign empty = (wp == rp);
    assign full  = (wp[DEPTH_LOG2] != rp[DEPTH_LOG2]) &&
                   (wp[DEPTH_LOG2-1:0] == rp[DEPTH_LOG2-1:0]);
    assign rdata = mem[rp[DEPTH_LOG2-1:0]];
    always_ff @(posedge clk) begin
        if (rst) begin
            wp <= '0; rp <= '0;
        end else begin
            if (wr && !full) begin
                mem[wp[DEPTH_LOG2-1:0]] <= wdata;
                wp <= wp + 1;
            end
            if (rd && !empty) rp <= rp + 1;
        end
    end
endmodule
