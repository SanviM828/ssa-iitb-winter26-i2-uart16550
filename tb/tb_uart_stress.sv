// SPDX-License-Identifier: Apache-2.0
// -----------------------------------------------------------------------------
// tb_uart_stress: Week 3 test T16 - random stress through loopback.
//
//   * N pseudo-random bytes (default 10000) are written to THR with random
//     inter-byte gaps (bursts, medium gaps and gaps longer than a frame).
//   * The UART is in internal loopback (MCR[4] = 1), 8N1, FIFOs enabled,
//     polled operation.  One software "driver" thread does everything, as a
//     real driver would: it sends when allowed and drains RBR at random times
//     (sometimes it deliberately stops reading so that the RX FIFO fills).
//   * The number of bytes in flight (sent - received) never exceeds 16, so by
//     construction neither FIFO can overflow; any overrun is therefore a bug.
//   * Every received byte is compared with the byte sent at the same index.
//     Mismatches are classified as corrupted / duplicated / skipped.
//   * LSR error bits (PE, FE, BI, OE) must never appear.
//   * After the last byte a quiet period must show no extra byte.
//
// Reproducibility: the data and gap sequences come from two xorshift32
// generators with fixed seeds (parameters), independent of any simulator
// random-number behaviour.
//
// Simulation speed: DIV = 2 (one bit = 32 clocks, one 8N1 frame = 320 clocks).
// This only shortens simulated time.  Divisor 2 is a legal divisor of the
// baud generator (spec U1/P7); the FIFO, register and loopback logic being
// stressed do not depend on the divisor.  Behaviour at 115200 / 230400 baud is
// covered by T05 to T10 and T15 at the real divisors.
//
// Final line on success:  TB_RESULT: PASS T16 — 10000 bytes, 0 errors
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module tb_uart_stress #(
    parameter int          N         = 10000,
    parameter int          DIV       = 2,
    parameter logic [31:0] SEED_DATA = 32'hC0FFEE01,
    parameter logic [31:0] SEED_GAP  = 32'h1BADB002
);
    localparam int BIT   = 16 * DIV;
    localparam int FRAME = 10 * BIT;

    logic       clk = 1'b0;
    logic       rst = 1'b1;
    logic [2:0] addr = 3'd0;
    logic [7:0] wdata = 8'd0;
    logic       wr = 1'b0, rd = 1'b0;
    logic       rxd = 1'b1;                              // external pin idles high
    wire  [7:0] rdata;
    wire        irq, txd;

    uart16550_top dut (
        .clk(clk), .rst(rst), .addr(addr), .wdata(wdata), .rdata(rdata),
        .wr(wr), .rd(rd), .irq(irq), .rxd(rxd), .txd(txd)
    );

    always #5 clk = ~clk;

    // ---- cycle counter and watchdog (cycles, so it scales with DIV and gaps)
    longint unsigned cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    localparam longint unsigned MAX_CYCLES = 64'(N) * 64'(FRAME) * 8 + 64'd2_000_000;
    initial begin : watchdog
        wait (cyc > MAX_CYCLES);
        $display("TB_RESULT: FAIL T16 - timeout after %0d cycles", cyc);
        $fatal(1, "timeout");
    end

    // ---- deterministic PRNG
    function automatic logic [31:0] xs32(input logic [31:0] x);
        logic [31:0] t;
        begin
            t = x;
            t = t ^ (t << 13);
            t = t ^ (t >> 17);
            t = t ^ (t << 5);
            xs32 = t;
        end
    endfunction

    // ---- bus tasks (spec Section 4: one-cycle strobe, rdata valid in the next cycle)
    task cycle;
        begin @(posedge clk); #1; end
    endtask

    task bus_write(input logic [2:0] a, input logic [7:0] d);
        begin
            addr = a; wdata = d; wr = 1'b1; rd = 1'b0;
            cycle;
            wr = 1'b0; addr = 3'd0; wdata = 8'd0;
        end
    endtask

    task bus_read(input logic [2:0] a, output logic [7:0] d);
        begin
            addr = a; rd = 1'b1; wr = 1'b0;
            cycle;
            rd = 1'b0; addr = 3'd0;
            d = rdata;
        end
    endtask

    task fail_now(input string msg);
        begin
            $display("TB_RESULT: FAIL T16 - %s", msg);
            $fatal(1, "%s", msg);
        end
    endtask

    // ---- expected data
    logic [7:0] expq [0:N-1];

    int unsigned errors = 0;
    task report_error(input int idx, input logic [7:0] exp, input logic [7:0] act, input string why);
        begin
            errors++;
            if (errors <= 20)
                $display("[T16] ERROR byte %0d: expected 0x%02h, got 0x%02h (%s)", idx, exp, act, why);
            else if (errors == 21)
                $display("[T16] further errors suppressed");
        end
    endtask

    // ---- gap generator: bursts, medium gaps, and gaps longer than a frame
    function automatic int unsigned pick_gap(input logic [31:0] r);
        int unsigned sel;
        begin
            sel = r[3:0];
            if (sel < 10)       pick_gap = r[11:8];                         // 0..15 cycles: bursts
            else if (sel < 15)  pick_gap = (r[27:8] % 400);                 // 0..399
            else                pick_gap = 300 + (r[27:8] % 1500);          // > one frame
        end
    endfunction

    // ---------------------------------------------------------------- main
    int unsigned sent = 0, recvd = 0;
    logic [31:0] sd = SEED_DATA, sg = SEED_GAP;
    longint unsigned next_send = 0, next_read = 0;
    logic [7:0] d, got, lsr;
    int unsigned next_report = 1000;
    int unsigned max_inflight = 0;
    int unsigned lazy_pauses = 0;
    bit          dup_hint, skip_hint;

    initial begin
        repeat (4) cycle;
        rst = 1'b0;
        cycle;

        // ---- initialisation: 8N1, divisor DIV, FIFOs on, loopback, polled
        bus_write(3'd3, 8'h83);
        bus_write(3'd0, 8'(DIV));
        bus_write(3'd1, 8'(DIV >> 8));
        bus_write(3'd3, 8'h03);
        bus_write(3'd2, 8'h07);
        bus_write(3'd4, 8'h10);
        bus_write(3'd1, 8'h00);
        bus_read(3'd4, got);
        if (got !== 8'h10) fail_now("MCR loopback bit did not read back");
        bus_read(3'd5, lsr);
        if (lsr !== 8'h60) fail_now("LSR not idle before the test");
        $display("[T16] start: N=%0d, divisor=%0d, seeds %08h / %08h", N, DIV, SEED_DATA, SEED_GAP);

        // ---- the single driver thread
        while (recvd < N) begin
            // sender: allowed when its gap has elapsed and fewer than 16 bytes are in flight
            if (sent < N && cyc >= next_send && (sent - recvd) < 16) begin
                sd = xs32(sd);
                d  = sd[15:8];
                expq[sent] = d;
                bus_write(3'd0, d);
                sent++;
                sg = xs32(sg);
                next_send = cyc + pick_gap(sg);
                if ((sent - recvd) > max_inflight) max_inflight = sent - recvd;
            end

            // receiver: poll LSR, pop when data is ready; sometimes stop reading for a while
            if (cyc >= next_read) begin
                bus_read(3'd5, lsr);
                if ((lsr & 8'h9E) != 8'h00)             // OE, PE, FE, BI, RXERR must stay clear
                    report_error(recvd, 8'h00, lsr, "unexpected LSR error bits");
                if (lsr[0]) begin
                    bus_read(3'd0, got);
                    if (recvd >= sent) begin
                        report_error(recvd, 8'h00, got, "extra byte (more received than sent)");
                    end else if (got !== expq[recvd]) begin
                        dup_hint  = (recvd > 0) && (got === expq[recvd - 1]);
                        skip_hint = (recvd + 1 < sent) && (got === expq[recvd + 1]);
                        if (dup_hint)       report_error(recvd, expq[recvd], got, "duplicated byte");
                        else if (skip_hint) report_error(recvd, expq[recvd], got, "skipped byte");
                        else                report_error(recvd, expq[recvd], got, "corrupted byte");
                    end
                    recvd++;
                    sg = xs32(sg);
                    if (sg[7:4] == 4'd0) begin            // lazy reader: pause, FIFO fills up
                        next_read = cyc + 100 + (sg[23:12] % 600);
                        lazy_pauses++;
                    end
                    if (recvd >= next_report) begin
                        $display("[T16] %0d / %0d bytes received, %0d errors, %0d cycles",
                                 recvd, N, errors, cyc);
                        next_report += 1000;
                    end
                end
            end
            cycle;                                        // minimum idle cycle per loop pass
        end

        // ---- quiet period: nothing more may arrive, the transmitter must be idle
        repeat (4 * FRAME) cycle;
        bus_read(3'd5, lsr);
        if (lsr !== 8'h60) begin
            report_error(N, 8'h60, lsr, "LSR not idle after the last byte (extra data or busy)");
        end
        bus_read(3'd0, got);
        if (got !== 8'h00) report_error(N, 8'h00, got, "RBR not empty after the test");

        $display("[T16] finished: %0d sent, %0d received, max in flight %0d, %0d lazy-reader pauses, %0d cycles",
                 sent, recvd, max_inflight, lazy_pauses, cyc);
        if (errors == 0 && sent == N && recvd == N) begin
            $display("TB_RESULT: PASS T16 — %0d bytes, 0 errors", N);
            $finish;
        end else begin
            $display("TB_RESULT: FAIL T16 — %0d bytes, %0d errors", N, errors);
            $fatal(1, "T16 failed");
        end
    end
endmodule
