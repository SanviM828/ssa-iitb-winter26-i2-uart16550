// SPDX-License-Identifier: Apache-2.0
// -----------------------------------------------------------------------------
// tb_uart_loopback: Week 3 test T15 (loopback mode) on the real top level.
//
// Checks (spec Section 3.2 MCR/MSR, datasheet 8.6.7):
//   * MCR[4] = 1: bytes written to THR travel through the real transmitter and
//     receiver and come back through RBR, in order, with no line errors.
//   * txd is held HIGH for the whole time loopback is enabled.
//   * The external rxd pin is disconnected: a hostile host keeps sending frames
//     on rxd during loopback and none of them may be received.
//   * A full 16-byte burst round-trips (TX FIFO -> RX FIFO exactly full, no OE).
//   * Parity formats (8E1, 8O1) loop back without parity errors.
//   * MSR upper nibble mirrors MCR[3:0] in loopback (DCD=OUT2, RI=OUT1,
//     DSR=DTR, CTS=RTS).
//   * MCR[4] = 0: txd carries the serial stream again (decoded and compared),
//     transmitted data is NOT looped back, and the external rxd works again.
//
// The reset divisor (54, 115200 baud at 100 MHz) is used and the reset value of
// DLL/DLM is read back first; change DIV to speed the run up.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module tb_uart_loopback;
    localparam int DIV = 54;
    localparam int BIT = 16 * DIV;

    logic       clk = 1'b0;
    logic       rst = 1'b1;
    logic [2:0] addr = 3'd0;
    logic [7:0] wdata = 8'd0;
    logic       wr = 1'b0, rd = 1'b0;
    logic       rxd = 1'b1;
    wire  [7:0] rdata;
    wire        irq, txd;

    uart16550_top dut (
        .clk(clk), .rst(rst), .addr(addr), .wdata(wdata), .rdata(rdata),
        .wr(wr), .rd(rd), .irq(irq), .rxd(rxd), .txd(txd)
    );

    always #5 clk = ~clk;

    initial begin : watchdog
        #400_000_000;                                    // 400 ms simulated
        $display("TB_RESULT: FAIL tb_uart_loopback (timeout)");
        $fatal(1, "timeout");
    end

    task cycle;
        begin @(posedge clk); #1; end
    endtask

    task check(input bit cond, input string msg);
        begin
            if (!cond) begin
                $display("TB_RESULT: FAIL tb_uart_loopback : %s (t=%0t)", msg, $time);
                $fatal(1, "check failed: %s", msg);
            end
        end
    endtask

    task expect8(input logic [7:0] got, input logic [7:0] exp, input string msg);
        begin
            if (got !== exp) begin
                $display("  %s: got 0x%02h, expected 0x%02h", msg, got, exp);
                check(1'b0, msg);
            end
        end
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

    task expect_read(input logic [2:0] a, input logic [7:0] e, input string msg);
        logic [7:0] v;
        begin
            bus_read(a, v);
            expect8(v, e, msg);
        end
    endtask

    // ---- txd must stay high while loopback is enabled
    bit loop_on = 1'b0;
    int txd_violations = 0;
    always @(posedge clk) if (loop_on && txd !== 1'b1) txd_violations <= txd_violations + 1;

    // ---- transmit-side frame decoder (8N1)
    logic [7:0] tx_seen [0:63];
    int         tx_n   = 0;
    int         tx_bad = 0;
    initial begin : tx_monitor
        logic [7:0] d;
        forever begin
            @(negedge txd);
            repeat (BIT / 2) @(posedge clk);
            if (txd !== 1'b0) begin
                tx_bad++;
            end else begin
                for (int b = 0; b < 8; b++) begin
                    repeat (BIT) @(posedge clk);
                    d[b] = txd;
                end
                repeat (BIT) @(posedge clk);
                if (txd !== 1'b1) tx_bad++;
                tx_seen[tx_n % 64] = d;
                tx_n++;
            end
        end
    end

    // ---- host serial source on rxd
    task send_frame(input logic [7:0] d);
        begin
            rxd = 1'b0; repeat (BIT) cycle;
            for (int b = 0; b < 8; b++) begin
                rxd = d[b]; repeat (BIT) cycle;
            end
            rxd = 1'b1; repeat (BIT) cycle;
        end
    endtask

    // "hostile" host: while enabled it keeps sending all-zero and 0xA5 frames.
    // noise_busy tells the main thread when the generator has really stopped, so
    // that it never shares rxd with the normal host frames used later.
    bit noise_en   = 1'b0;
    bit noise_busy = 1'b0;
    int noise_frames = 0;
    initial begin : noise_gen
        forever begin
            wait (noise_en);
            noise_busy = 1'b1;
            send_frame(8'h00);
            noise_frames = noise_frames + 1;
            if (noise_en) begin
                send_frame(8'hA5);
                noise_frames = noise_frames + 1;
            end
            noise_busy = 1'b0;
        end
    end

    // wait (bounded) until the receiver has data, then pop it
    task pop_byte(output logic [7:0] d, input int max_cycles);
        logic [7:0] lsr;
        int t;
        begin
            lsr = 8'h00; t = 0;
            while (!lsr[0] && t < max_cycles) begin
                bus_read(3'd5, lsr);
                t = t + 1;
            end
            check(lsr[0], "timeout waiting for a received byte");
            check((lsr & 8'h1E) == 8'h00, "unexpected PE/FE/BI/OE in LSR");
            bus_read(3'd0, d);
        end
    endtask

    task wait_tx_empty(input int max_cycles);
        logic [7:0] lsr;
        int t;
        begin
            lsr = 8'h00; t = 0;
            while (lsr[6] !== 1'b1 && t < max_cycles) begin
                bus_read(3'd5, lsr);
                t = t + 1;
            end
            check(lsr[6] === 1'b1, "timeout waiting for TEMT");
        end
    endtask

    // ---------------------------------------------------------------- test
    logic [7:0] v, got;
    logic [7:0] seq [0:15];
    int         base;

    initial begin
        for (int i = 0; i < 16; i++) seq[i] = 8'(8'h5A ^ (i * 37 + 11));
        repeat (3) cycle;
        rst = 1'b0;
        cycle;

        // ---- standard initialisation (8N1, FIFOs on), polled operation
        bus_write(3'd3, 8'h83);
        expect_read(3'd0, 8'h36, "DLL reset value (divisor 54)");
        expect_read(3'd1, 8'h00, "DLM reset value");
        bus_write(3'd0, 8'(DIV));
        bus_write(3'd1, 8'(DIV >> 8));
        bus_write(3'd3, 8'h03);
        bus_write(3'd2, 8'h07);
        bus_write(3'd1, 8'h00);
        expect_read(3'd5, 8'h60, "initial LSR");
        check(txd === 1'b1, "txd idles high before loopback");

        // ---- enable loopback, check MCR readback
        bus_write(3'd4, 8'h10);
        loop_on = 1'b1;
        expect_read(3'd4, 8'h10, "MCR[4] reads back");
        repeat (8) cycle;
        check(txd === 1'b1, "txd high right after enabling loopback");

        // ---- A: eight bytes in a row, with a hostile external rxd
        noise_en = 1'b1;
        base = tx_n;
        for (int i = 0; i < 8; i++) bus_write(3'd0, seq[i]);
        for (int i = 0; i < 8; i++) begin
            pop_byte(got, 200_000);
            expect8(got, seq[i], "A: loopback byte");
        end
        wait_tx_empty(50_000);
        expect_read(3'd5, 8'h60, "A: LSR idle after 8 bytes (nothing extra received)");
        check(tx_n == base, "A: no frame appeared on txd during loopback");

        // ---- B: 16-byte burst fills the RX FIFO exactly, no overrun
        for (int i = 0; i < 16; i++) bus_write(3'd0, seq[i]);
        wait_tx_empty(400_000);
        repeat (2 * BIT) cycle;
        expect_read(3'd5, 8'h61, "B: 16 bytes queued, DR set, OE clear");
        for (int i = 0; i < 16; i++) begin
            bus_read(3'd0, got);
            expect8(got, seq[i], "B: burst byte order");
        end
        expect_read(3'd5, 8'h60, "B: FIFO empty after 16 reads");
        noise_en = 1'b0;
        wait (noise_busy == 1'b0);                       // generator has finished its last frame

        // ---- C: parity formats loop back cleanly
        for (int fmt = 0; fmt < 2; fmt++) begin
            bus_write(3'd3, fmt == 0 ? 8'h1B : 8'h0B);   // even, then odd parity
            for (int i = 0; i < 4; i++) bus_write(3'd0, seq[i + 4*fmt]);
            for (int i = 0; i < 4; i++) begin
                pop_byte(got, 300_000);
                expect8(got, seq[i + 4*fmt], "C: parity loopback byte");
            end
            wait_tx_empty(50_000);
            expect_read(3'd5, 8'h60, "C: no parity error flagged");
        end
        bus_write(3'd3, 8'h03);

        // ---- D: MSR mirrors MCR[3:0] in loopback (upper nibble compared only)
        bus_write(3'd4, 8'h1A);                          // LOOP | OUT2 | RTS
        repeat (4) cycle;
        bus_read(3'd6, v);  expect8(v & 8'hF0, 8'h90, "D: MSR[7:4] = DCD,CTS for OUT2,RTS");
        bus_write(3'd4, 8'h15);                          // LOOP | OUT1 | DTR
        repeat (4) cycle;
        bus_read(3'd6, v);  expect8(v & 8'hF0, 8'h60, "D: MSR[7:4] = RI,DSR for OUT1,DTR");
        bus_write(3'd4, 8'h1F);
        repeat (4) cycle;
        bus_read(3'd6, v);  expect8(v & 8'hF0, 8'hF0, "D: all four mirrored");
        bus_write(3'd4, 8'h10);
        repeat (4) cycle;
        bus_read(3'd6, v);  bus_read(3'd6, v);
        expect8(v, 8'h00, "D: MSR back to zero (deltas cleared by the read)");

        check(txd_violations == 0, "txd must stay high for the whole loopback period");
        check(tx_bad == 0, "no malformed txd frame");

        // ---- E: disable loopback: txd carries the stream, nothing is looped back
        loop_on = 1'b0;
        bus_write(3'd4, 8'h00);
        expect_read(3'd4, 8'h00, "E: MCR cleared");
        base = tx_n;
        bus_write(3'd0, 8'h3C);
        wait_tx_empty(50_000);
        repeat (2 * BIT) cycle;
        check(tx_n == base + 1, "E: one frame on txd with loopback off");
        expect8(tx_seen[base % 64], 8'h3C, "E: txd frame content");
        expect_read(3'd5, 8'h60, "E: nothing received from the transmitter in normal mode");

        // external rxd works again
        send_frame(8'hD2);
        repeat (4) cycle;
        pop_byte(got, 1000);
        expect8(got, 8'hD2, "E: external rxd received after loopback is disabled");
        expect_read(3'd5, 8'h60, "E: idle");

        // ---- F: loopback can be re-enabled
        bus_write(3'd4, 8'h10);
        loop_on = 1'b1;
        repeat (4) cycle;
        bus_write(3'd0, 8'hE7);
        pop_byte(got, 200_000);
        expect8(got, 8'hE7, "F: loopback works after being re-enabled");
        check(txd_violations == 0, "F: txd high in loopback");

        $display("INFO: %0d hostile frames were sent on rxd during loopback and none was received", noise_frames);
        $display("TB_RESULT: PASS tb_uart_loopback (T15)");
        $finish;
    end
endmodule
