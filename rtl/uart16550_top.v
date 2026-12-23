// SPDX-License-Identifier: Apache-2.0
// -----------------------------------------------------------------------------
// uart16550_top: 16550-compatible UART core (board independent).
//   Ports: clk, rst (sync, active high), register bus addr/wdata/rdata/wr/rd,
//   irq, rxd, txd.  No chip select, no modem pins (spec Sections 2 and 4).
//   Loopback (MCR[4]): the transmitter output feeds the receiver and the txd
//   pin is held high (datasheet 8.6.7).
// -----------------------------------------------------------------------------
module uart16550_top #(
    parameter integer CLK_HZ    = 100000000,   // documentation / testbench use
    parameter [15:0]  DIV_RESET = 16'd54       // 115200 baud at 100 MHz
) (
    input  wire       clk,
    input  wire       rst,
    input  wire [2:0] addr,
    input  wire [7:0] wdata,
    output wire [7:0] rdata,
    input  wire       wr,
    input  wire       rd,
    output wire       irq,
    input  wire       rxd,
    output wire       txd
);
    // ---- shared 16x tick
    wire [15:0] div;
    wire        div_load, tick16;
    baud_generator u_baud (
        .clk(clk), .rst(rst), .div(div), .div_load(div_load), .tick16(tick16)
    );

    // ---- register block
    wire        pen, eps, loop_en;
    wire        tx_push, tx_clr, tx_full, tx_empty, tx_busy;
    wire [7:0]  tx_din;
    wire        rx_pop, rx_clr, rx_clr_flags, rx_empty, rx_full, rx_any_flag;
    wire [10:0] rx_head, rx_next;
    wire [4:0]  rx_count;
    wire        rx_valid, rx_pe, rx_fe, rx_bi;
    wire [7:0]  rx_data;

    uart_registers #(.DIV_RESET(DIV_RESET)) u_regs (
        .clk(clk), .rst(rst),
        .addr(addr), .wdata(wdata), .rdata(rdata), .wr(wr), .rd(rd), .irq(irq),
        .div(div), .div_load(div_load),
        .pen(pen), .eps(eps), .loop_en(loop_en),
        .tx_push(tx_push), .tx_din(tx_din), .tx_clr(tx_clr),
        .tx_full(tx_full), .tx_empty(tx_empty), .tx_busy(tx_busy),
        .rx_pop(rx_pop), .rx_clr(rx_clr), .rx_clr_flags(rx_clr_flags),
        .rx_head(rx_head), .rx_next(rx_next), .rx_empty(rx_empty),
        .rx_full(rx_full), .rx_count(rx_count), .rx_any_flag(rx_any_flag),
        .rx_evt(rx_valid), .rx_evt_flags({rx_pe, rx_fe, rx_bi})
    );

    // ---- TX path: FIFO -> transmitter
    wire [7:0] tx_head;
    wire [7:0] tx_next_unused;
    wire [4:0] tx_count_unused;
    wire       tx_flag_unused;
    wire       tx_pop;
    wire       tx_line;

    uart_fifo #(.WIDTH(8), .FLAG_W(0)) u_tx_fifo (
        .clk(clk), .rst(rst), .clr(tx_clr),
        .push(tx_push), .din(tx_din), .pop(tx_pop), .clr_flags(1'b0),
        .dout(tx_head), .dout_next(tx_next_unused),
        .full(tx_full), .empty(tx_empty),
        .count(tx_count_unused), .any_flag(tx_flag_unused)
    );

    uart_tx u_tx (
        .clk(clk), .rst(rst), .tick16(tick16), .pen(pen), .eps(eps),
        .tx_valid(~tx_empty), .tx_data(tx_head), .tx_pop(tx_pop),
        .txd(tx_line), .busy(tx_busy)
    );

    assign txd = loop_en ? 1'b1 : tx_line;

    // ---- RX path: receiver -> FIFO
    wire rx_line = loop_en ? tx_line : rxd;

    uart_rx u_rx (
        .clk(clk), .rst(rst), .tick16(tick16), .rxd_in(rx_line),
        .pen(pen), .eps(eps),
        .valid(rx_valid), .data(rx_data), .pe(rx_pe), .fe(rx_fe), .bi(rx_bi)
    );

    uart_fifo #(.WIDTH(11), .FLAG_W(3)) u_rx_fifo (
        .clk(clk), .rst(rst), .clr(rx_clr),
        .push(rx_valid), .din({rx_data, rx_pe, rx_fe, rx_bi}),
        .pop(rx_pop), .clr_flags(rx_clr_flags),
        .dout(rx_head), .dout_next(rx_next),
        .full(rx_full), .empty(rx_empty),
        .count(rx_count), .any_flag(rx_any_flag)
    );
endmodule
