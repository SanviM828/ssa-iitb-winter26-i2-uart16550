// SPDX-License-Identifier: Apache-2.0
// Self-checking testbench for uart_tx (T05: frame format, bit timing, parity).
// A baud_generator with a small divisor supplies tick16; a tiny queue models the
// TX FIFO.  Every txd transition is logged and must fall on an exact multiple of
// the bit time (16 ticks) from the start edge.
`timescale 1ns/1ps
module tb_uart_tx;
    localparam DIV = 4;                 // clocks per tick16
    localparam BIT = 16 * DIV;          // clocks per bit

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg         pen = 1'b0, eps = 1'b0;
    wire        tick16, tx_pop, txd, busy;
    integer     cyc = 0;

    // ---- TX FIFO model
    reg [7:0]   q [0:63];
    integer     qh = 0, qt = 0, pops = 0;
    wire        tx_valid = (qh != qt);
    wire [7:0]  tx_data  = q[qh % 64];
    always @(posedge clk) if (tx_pop) begin qh <= qh + 1; pops <= pops + 1; end

    baud_generator bg (.clk(clk), .rst(rst), .div(16'd4), .div_load(1'b0), .tick16(tick16));
    uart_tx dut (.clk(clk), .rst(rst), .tick16(tick16), .pen(pen), .eps(eps),
                 .tx_valid(tx_valid), .tx_data(tx_data), .tx_pop(tx_pop),
                 .txd(txd), .busy(busy));

    always #5 clk = ~clk;
    always @(posedge clk) cyc <= cyc + 1;

    initial begin : watchdog
        #20_000_000;
        $display("TB_RESULT: FAIL tb_uart_tx (timeout)");
        $fatal(1, "timeout");
    end

    task check(input cond, input string msg);
        begin
            if (!cond) begin
                $display("TB_RESULT: FAIL tb_uart_tx : %0s", msg);
                $fatal(1, "check failed: %0s", msg);
            end
        end
    endtask

    task cycle; begin @(posedge clk); #1; end endtask
    task enqueue(input [7:0] d); begin q[qt % 64] = d; qt = qt + 1; end endtask

    // ---- transition log (cycle number of every txd change)
    integer tlog [0:255];
    integer tn = 0;
    always @(txd) begin
        if (!rst) begin tlog[tn % 256] = cyc; tn = tn + 1; end
    end

    // Capture one frame. Returns the data, the parity bit, the stop bit and the
    // cycle of the start edge.  All timing is checked against exact bit times.
    integer start_cyc, t0, kk;
    reg [7:0] cap;
    reg       cap_p, cap_stop;
    task capture(input has_par, output [7:0] d, output p, output stp, output integer sc);
        integer b, t_first, last_t;
        begin
            t_first = tn;
            // wait for the start edge
            while (txd !== 1'b0) cycle;
            sc = cyc;
            // start bit must be low in the middle of the bit
            repeat (BIT/2) cycle;
            check(txd === 1'b0, "start bit not low at mid-bit");
            for (b = 0; b < 8; b = b + 1) begin
                repeat (BIT) cycle;
                d[b] = txd;
            end
            if (has_par) begin
                repeat (BIT) cycle;
                p = txd;
            end else p = 1'b0;
            repeat (BIT) cycle;
            stp = txd;
            check(stp === 1'b1, "stop bit not high");
            // every transition inside this frame must lie on a bit boundary
            for (b = t_first; b < tn; b = b + 1) begin
                check(((tlog[b % 256] - sc) % BIT) == 0, "txd transition off the 16-tick bit grid");
                check((tlog[b % 256] - sc) <= (has_par ? 10 : 9) * BIT, "transition after stop bit start");
            end
        end
    endtask

    function par_expected(input [7:0] d, input even);
        par_expected = even ? (^d) : ~(^d);
    endfunction

    integer      i, sc1, sc2;
    reg [7:0]    gd;
    reg          gp, gs;
    reg [7:0]    vec [0:7];
    initial begin
        vec[0] = 8'h55; vec[1] = 8'hA3; vec[2] = 8'h00; vec[3] = 8'hFF;
        vec[4] = 8'h01; vec[5] = 8'h80; vec[6] = 8'h7E; vec[7] = 8'h96;
        repeat (4) cycle;
        rst = 1'b0;
        repeat (10) cycle;
        check(txd === 1'b1, "txd must idle high");
        check(busy === 1'b0, "busy must be low when idle");

        // ---- 8N1
        pen = 0; eps = 0;
        for (i = 0; i < 8; i = i + 1) begin
            enqueue(vec[i]);
            capture(1'b0, gd, gp, gs, sc1);
            check(gd === vec[i], "8N1 data mismatch (LSB first)");
        end
        // ---- 8E1 (even parity: total number of ones even)
        pen = 1; eps = 1;
        for (i = 0; i < 8; i = i + 1) begin
            enqueue(vec[i]);
            capture(1'b1, gd, gp, gs, sc1);
            check(gd === vec[i], "8E1 data mismatch");
            check(gp === par_expected(vec[i], 1'b1), "8E1 parity bit wrong");
            check(((^gd) ^ gp) === 1'b0, "8E1 total ones not even");
        end
        // ---- 8O1
        pen = 1; eps = 0;
        for (i = 0; i < 8; i = i + 1) begin
            enqueue(vec[i]);
            capture(1'b1, gd, gp, gs, sc1);
            check(gd === vec[i], "8O1 data mismatch");
            check(gp === par_expected(vec[i], 1'b0), "8O1 parity bit wrong");
            check(((^gd) ^ gp) === 1'b1, "8O1 total ones not odd");
        end

        // ---- back-to-back: 4 bytes queued together, no idle gap between frames
        pen = 0; eps = 0;
        repeat (BIT) cycle;                          // let the stop bit finish
        pops = 0;
        enqueue(8'hC3); enqueue(8'h3C); enqueue(8'hA5); enqueue(8'h5A);
        capture(1'b0, gd, gp, gs, sc1); check(gd === 8'hC3, "b2b byte 0");
        capture(1'b0, gd, gp, gs, sc2); check(gd === 8'h3C, "b2b byte 1");
        check((sc2 - sc1) == 10 * BIT, "frames not back to back (expected 10 bit times)");
        sc1 = sc2;
        capture(1'b0, gd, gp, gs, sc2); check(gd === 8'hA5, "b2b byte 2");
        check((sc2 - sc1) == 10 * BIT, "frame gap 2");
        sc1 = sc2;
        capture(1'b0, gd, gp, gs, sc2); check(gd === 8'h5A, "b2b byte 3");
        check((sc2 - sc1) == 10 * BIT, "frame gap 3");
        check(pops == 4, "wrong number of FIFO pops");

        // ---- start-bit width for an all-ones byte is exactly 16 ticks
        repeat (BIT) cycle;
        enqueue(8'hFF);
        while (txd !== 1'b0) cycle;
        t0 = cyc;
        while (txd !== 1'b1) cycle;
        check((cyc - t0) == BIT, "start bit is not exactly 16 ticks");

        // ---- all-zero byte: low for start + 8 data bits = 9 bit times
        repeat (3 * BIT) cycle;
        enqueue(8'h00);
        while (txd !== 1'b0) cycle;
        t0 = cyc;
        while (txd !== 1'b1) cycle;
        check((cyc - t0) == 9 * BIT, "0x00 frame low time != 9 bit times");

        // ---- busy drops after the stop bit
        repeat (3 * BIT) cycle;
        check(busy === 1'b0, "busy should be low after the frame");
        check(txd === 1'b1, "txd must return to idle high");

        $display("TB_RESULT: PASS tb_uart_tx");
        $finish;
    end
endmodule
