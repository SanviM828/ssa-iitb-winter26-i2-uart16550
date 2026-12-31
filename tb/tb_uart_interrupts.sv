// SPDX-License-Identifier: Apache-2.0
// -----------------------------------------------------------------------------
// tb_uart_interrupts: Week 3 tests T11, T12, T13 and T14 on the real top level.
//
//   T11  RX trigger levels 1/4/8/14: irq and IIR below, at and above each level
//   T12  FIFO reset (FCR[1], FCR[2]) with data present; side-effect isolation
//   T13  IIR codes and priority: line status > RX data > THRE > none
//   T14  Interrupt clearing and IER masking, irq/IIR consistency
//
// Received characters are produced by a host model on the rxd pin (not injected
// into the FIFO), so the real receiver, RX FIFO and register block are
// exercised.  The transmit side is observed by a frame decoder on txd.
//
// Divisor 2 is used for simulation speed only (one bit = 32 clocks).  The logic
// under test does not depend on the divisor; baud-accuracy at the real divisors
// is covered by T05/T06 and the baud table.
//
// Expected values follow spec/uart16550_week1_spec.md Sections 3.4 to 3.6.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module tb_uart_interrupts;
    localparam int DIV = 2;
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

    always #5 clk = ~clk;                               // 100 MHz

    initial begin : watchdog
        #100_000_000;                                   // 100 ms of simulated time
        $display("TB_RESULT: FAIL tb_uart_interrupts (timeout)");
        $fatal(1, "timeout");
    end

    // ------------------------------------------------------------ helpers
    task cycle;
        begin @(posedge clk); #1; end
    endtask

    task check(input bit cond, input string msg);
        begin
            if (!cond) begin
                $display("TB_RESULT: FAIL tb_uart_interrupts : %s (t=%0t)", msg, $time);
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

    // ---- register bus (spec Section 4): strobe one cycle, rdata valid next cycle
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

    // IIR read that also checks irq == ~IIR[0] (interrupt output consistent with IIR)
    task read_iir(output logic [7:0] v);
        logic irq_before;
        begin
            irq_before = irq;
            bus_read(3'd2, v);
            if (irq_before !== ~v[0]) begin
                $display("  irq=%b but IIR=0x%02h", irq_before, v);
                check(1'b0, "irq output inconsistent with IIR[0]");
            end
        end
    endtask

    task expect_iir(input logic [7:0] e, input string msg);
        logic [7:0] v;
        begin
            read_iir(v);
            expect8(v, e, msg);
        end
    endtask

    task expect_irq(input bit e, input string msg);
        begin
            check(irq === e, msg);
        end
    endtask

    // ---- host serial model. par_mode: 0 none, 1 even, 2 odd.
    task send_frame(input logic [7:0] d, input int par_mode, input bit bad_par, input bit stop_lvl);
        logic p;
        begin
            rxd = 1'b0; repeat (BIT) cycle;
            for (int b = 0; b < 8; b++) begin
                rxd = d[b]; repeat (BIT) cycle;
            end
            if (par_mode != 0) begin
                p = (par_mode == 1) ? (^d) : ~(^d);
                if (bad_par) p = ~p;
                rxd = p; repeat (BIT) cycle;
            end
            rxd = stop_lvl; repeat (BIT) cycle;
            rxd = 1'b1;
            repeat (6) cycle;                            // receiver has pushed the entry by now
        end
    endtask

    task send_break;
        begin
            rxd = 1'b0; repeat (12 * BIT) cycle;
            rxd = 1'b1; repeat (BIT + 6) cycle;
        end
    endtask

    // ---- transmit-side frame decoder (8N1 only)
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

    // ---- reset + standard initialisation sequence (spec Section 3.7)
    task fresh(input logic [7:0] lcr, input logic [7:0] fcr, input logic [7:0] ier);
        begin
            rst = 1'b1; cycle; cycle; rst = 1'b0; cycle;
            bus_write(3'd3, 8'h83);                      // DLAB = 1
            bus_write(3'd0, 8'(DIV));                    // DLL
            bus_write(3'd1, 8'(DIV >> 8));               // DLM
            bus_write(3'd3, lcr);                        // line format, DLAB = 0
            bus_write(3'd2, fcr);                        // FIFO enable / reset / trigger
            bus_write(3'd1, ier);                        // interrupt enables
        end
    endtask

    // let any transmission in progress finish (frame = 10..11 bits at most)
    task tx_settle;
        begin repeat (14 * BIT) cycle; end
    endtask

    // ---------------------------------------------------------------- tests
    logic [7:0] v, v2;
    int         lvl, trig_lvl, n, kind, base;
    int         levels [0:3];
    logic [7:0] fcr_bits;
    logic [7:0] lsr_exp;

    initial begin
        levels[0] = 1; levels[1] = 4; levels[2] = 8; levels[3] = 14;
        repeat (3) cycle;

        // =====================================================================
        // T11: RX trigger levels 1, 4, 8, 14
        // =====================================================================
        for (lvl = 0; lvl < 4; lvl++) begin
            trig_lvl = levels[lvl];
            fcr_bits = {lvl[1:0], 6'b000111};            // trigger bits + enable + both resets
            fresh(8'h03, fcr_bits, 8'h01);               // IER[0] = receive data available
            expect_irq(1'b0, "T11 irq low with an empty FIFO");
            expect_iir(8'hC1, "T11 IIR idle");
            for (n = 1; n <= 16; n++) begin
                send_frame(8'(8'h30 + n), 0, 1'b0, 1'b1);
                expect_irq(n >= trig_lvl, "T11 irq vs trigger level (fill)");
                expect_iir((n >= trig_lvl) ? 8'hC4 : 8'hC1, "T11 IIR vs trigger level (fill)");
                expect_read(3'd5, 8'h61, "T11 LSR: DR set, no errors, no overrun");
            end
            // drain: the interrupt must drop as soon as the count falls below the level
            for (n = 16; n >= 1; n--) begin
                expect_read(3'd0, 8'(8'h30 + (17 - n)), "T11 RBR order");
                expect_irq((n - 1) >= trig_lvl, "T11 irq vs trigger level (drain)");
                expect_iir(((n - 1) >= trig_lvl) ? 8'hC4 : 8'hC1, "T11 IIR vs trigger level (drain)");
            end
            expect_read(3'd5, 8'h60, "T11 LSR empty");
        end

        // =====================================================================
        // T12: FIFO reset
        // =====================================================================
        // (a) RX reset with data present (partly full, then completely full)
        fresh(8'h03, 8'h07, 8'h00);
        for (n = 0; n < 5; n++) send_frame(8'(8'hA0 + n), 0, 1'b0, 1'b1);
        expect_read(3'd5, 8'h61, "T12a RX data present before reset");
        bus_write(3'd2, 8'h03);                          // FCR: enable + RX reset
        expect_read(3'd5, 8'h60, "T12a LSR after RX FIFO reset: DR cleared");
        expect_read(3'd0, 8'h00, "T12a RBR reads 0 on an empty FIFO");
        send_frame(8'h77, 0, 1'b0, 1'b1);
        expect_read(3'd0, 8'h77, "T12a FIFO usable after reset");
        for (n = 0; n < 16; n++) send_frame(8'(8'hC0 + n), 0, 1'b0, 1'b1);
        expect_read(3'd5, 8'h61, "T12a full FIFO, no overrun yet");
        bus_write(3'd2, 8'h03);
        expect_read(3'd5, 8'h60, "T12a LSR after resetting a full FIFO");
        send_frame(8'h12, 0, 1'b0, 1'b1);
        expect_read(3'd0, 8'h12, "T12a first byte after reset is the new byte");

        // (b) RX reset must NOT clear overrun / line-status pending state (spec I10)
        fresh(8'h03, 8'h07, 8'h04);                      // IER[2] = line status
        for (n = 0; n < 17; n++) send_frame(8'(n), 0, 1'b0, 1'b1);   // 17th overruns
        bus_write(3'd2, 8'h03);                          // RX FIFO reset
        expect_irq(1'b1, "T12b irq stays high: RLS_pend survives the FIFO reset");
        expect_iir(8'hC6, "T12b IIR still reports line status (overrun)");
        expect_read(3'd5, 8'h62, "T12b LSR: OE still set, DR cleared");
        expect_read(3'd5, 8'h60, "T12b OE cleared by the LSR read");
        expect_iir(8'hC1, "T12b nothing pending after the LSR read");

        // (c) RX reset must not clear a pending THRE interrupt
        fresh(8'h03, 8'h07, 8'h02);                      // IER[1] while THRE = 1 sets THRE_pend
        bus_write(3'd2, 8'h03);
        expect_irq(1'b1, "T12c irq stays high: THRE_pend survives an RX FIFO reset");
        expect_iir(8'hC2, "T12c THRE still pending");
        expect_iir(8'hC1, "T12c IIR read cleared THRE");

        // (d) TX reset with data queued: only the byte already in the shifter is sent
        fresh(8'h03, 8'h07, 8'h00);
        base = tx_n;
        for (n = 0; n < 8; n++) bus_write(3'd0, 8'(8'hA0 + n));
        repeat (10) cycle;                               // transmitter has taken the first byte
        expect_read(3'd5, 8'h00, "T12d LSR: THRE=0 while the TX FIFO holds data");
        bus_write(3'd2, 8'h05);                          // FCR: enable + TX reset
        expect_read(3'd5, 8'h20, "T12d LSR after TX reset: THRE=1, TEMT=0 (shifter busy)");
        repeat (4 * 11 * BIT) cycle;
        check(tx_n - base == 1, "T12d exactly one frame transmitted after the TX reset");
        expect8(tx_seen[base % 64], 8'hA0, "T12d the in-flight byte is the first one");
        expect_read(3'd5, 8'h60, "T12d LSR idle after the frame");
        bus_write(3'd0, 8'h5E);                          // TX FIFO usable again
        repeat (4 * 11 * BIT) cycle;
        check(tx_n - base == 2, "T12d second frame after the reset");
        expect8(tx_seen[(base + 1) % 64], 8'h5E, "T12d new byte transmitted");
        check(tx_bad == 0, "T12d no malformed frame on txd");
        // TX reset with an empty FIFO is harmless
        bus_write(3'd2, 8'h05);
        expect_read(3'd5, 8'h60, "T12d TX reset on an empty FIFO");

        // =====================================================================
        // T13: IIR identification and priority
        // =====================================================================
        // One scenario per line-status cause (PE, FE, BI, OE), FIFO mode. In each
        // case all three of line status, RX data and THRE are pending.
        for (kind = 0; kind < 4; kind++) begin
            case (kind)
                0: begin fresh(8'h1B, 8'h07, 8'h00); send_frame(8'h96, 1, 1'b1, 1'b1); lsr_exp = 8'hE5; end // parity error
                1: begin fresh(8'h03, 8'h07, 8'h00); send_frame(8'h5A, 0, 1'b0, 1'b0); lsr_exp = 8'hE9; end // framing error
                2: begin fresh(8'h03, 8'h07, 8'h00); send_break;                       lsr_exp = 8'hF9; end // break (BI + FE)
                default: begin fresh(8'h03, 8'h07, 8'h00);
                           for (n = 0; n < 17; n++) send_frame(8'(8'h40 + n), 0, 1'b0, 1'b1);
                           lsr_exp = 8'h63; end                                                          // overrun
            endcase
            bus_write(3'd1, 8'h07);                      // enable RDA, THRE and line status together
            expect_irq(1'b1, "T13 irq high with three sources pending");
            expect_iir(8'hC6, "T13 highest priority: receiver line status");
            expect_iir(8'hC6, "T13 reading IIR does not clear line status or THRE");
            expect_read(3'd5, lsr_exp, "T13 LSR value for this line-status cause");
            expect_iir(8'hC4, "T13 next priority: received data available");
            if (kind == 3) begin
                expect_read(3'd0, 8'h40, "T13 overrun case: first byte intact");
                expect_iir(8'hC4, "T13 still RDA with 15 bytes queued");
                for (n = 1; n < 16; n++) expect_read(3'd0, 8'(8'h40 + n), "T13 overrun case: byte order");
            end else begin
                bus_read(3'd0, v);                       // pop the single entry
            end
            expect_iir(8'hC2, "T13 next priority: THR empty");
            expect_iir(8'hC1, "T13 no interrupt pending (IIR read cleared THRE)");
            expect_irq(1'b0, "T13 irq low when nothing is pending");
            tx_settle;
        end

        // FIFOs disabled (FCR[0] = 0): IIR[7:6] = 00 and the codes are unchanged
        fresh(8'h1B, 8'h00, 8'h00);
        send_frame(8'h96, 1, 1'b1, 1'b1);                // parity error
        bus_write(3'd1, 8'h07);
        expect_iir(8'h06, "T13 FIFO off: line status, IIR[7:6]=00");
        expect_read(3'd5, 8'h65, "T13 FIFO off: LSR (LSR[7] is 0 in character mode)");
        expect_iir(8'h04, "T13 FIFO off: RDA");
        bus_read(3'd0, v);
        expect_iir(8'h02, "T13 FIFO off: THRE");
        expect_iir(8'h01, "T13 FIFO off: none");

        // =====================================================================
        // T14: interrupt clearing and masking
        // =====================================================================
        // (a) LSR read clears line status (and only that)
        fresh(8'h1B, 8'h07, 8'h04);
        send_frame(8'h96, 1, 1'b1, 1'b1);
        expect_irq(1'b1, "T14a irq high on parity error");
        expect_iir(8'hC6, "T14a line status pending");
        expect_read(3'd5, 8'hE5, "T14a LSR read returns the error and clears it");
        expect_irq(1'b0, "T14a irq low after the LSR read");
        expect_iir(8'hC1, "T14a line status cleared");
        expect_read(3'd5, 8'h61, "T14a second LSR read: flags gone, data still present");

        // (b) RBR pop clears RDA only when the count drops below the trigger level (trigger 4)
        fresh(8'h03, 8'h47, 8'h01);                      // trigger level 4
        for (n = 0; n < 5; n++) send_frame(8'(8'h10 + n), 0, 1'b0, 1'b1);
        expect_iir(8'hC4, "T14b RDA at 5 bytes (trigger 4)");
        expect_read(3'd0, 8'h10, "T14b pop 1");
        expect_iir(8'hC4, "T14b RDA still pending at 4 bytes (== trigger)");
        expect_read(3'd0, 8'h11, "T14b pop 2");
        expect_irq(1'b0, "T14b irq low once below the trigger level");
        expect_iir(8'hC1, "T14b RDA cleared at 3 bytes");
        expect_read(3'd5, 8'h61, "T14b data still readable below the trigger level");

        // (c) IIR read clears THRE only when THRE is the reported source
        fresh(8'h03, 8'h07, 8'h02);
        expect_irq(1'b1, "T14c THRE pending after enabling IER[1] with THRE=1");
        expect_iir(8'hC2, "T14c THRE reported");
        expect_irq(1'b0, "T14c irq low after the IIR read");
        expect_iir(8'hC1, "T14c THRE cleared by the IIR read");
        // THRE pending must survive an IIR read that reports a higher-priority cause
        fresh(8'h1B, 8'h07, 8'h00);
        send_frame(8'h96, 1, 1'b1, 1'b1);
        bus_write(3'd1, 8'h07);
        expect_iir(8'hC6, "T14c line status reported first");
        expect_read(3'd5, 8'hE5, "T14c clear line status");
        bus_read(3'd0, v);
        expect_iir(8'hC2, "T14c THRE still pending after reporting line status");
        expect_iir(8'hC1, "T14c THRE cleared by its own report");

        // (d) writing THR clears a pending THRE interrupt; it returns when the FIFO drains
        fresh(8'h03, 8'h07, 8'h02);
        bus_write(3'd0, 8'h21);
        bus_write(3'd0, 8'h22);                          // two bytes: FIFO non-empty for ~1 frame
        expect_irq(1'b0, "T14d THR write clears the THRE interrupt");
        expect_iir(8'hC1, "T14d THRE not pending while data is queued");
        repeat (3 * 11 * BIT) cycle;
        expect_irq(1'b1, "T14d THRE interrupt returns once the FIFO has drained");
        expect_iir(8'hC2, "T14d THRE pending again");
        expect_iir(8'hC1, "T14d cleared by the IIR read");
        tx_settle;

        // (e) IER masking
        // RDA: masking hides the interrupt, the condition persists
        fresh(8'h03, 8'h07, 8'h01);
        send_frame(8'h6C, 0, 1'b0, 1'b1);
        expect_irq(1'b1, "T14e RDA pending");
        bus_write(3'd1, 8'h00);
        expect_irq(1'b0, "T14e irq low when IER[0] = 0");
        expect_iir(8'hC1, "T14e masked RDA not reported");
        expect_read(3'd5, 8'h61, "T14e DR still set while masked");
        bus_write(3'd1, 8'h01);
        expect_irq(1'b1, "T14e RDA returns when unmasked (level condition)");
        expect_iir(8'hC4, "T14e IIR reports RDA again");
        bus_read(3'd0, v);
        // line status: masking hides it, pending state persists until an LSR read
        fresh(8'h1B, 8'h07, 8'h04);
        send_frame(8'h96, 1, 1'b1, 1'b1);
        expect_irq(1'b1, "T14e line status pending");
        bus_write(3'd1, 8'h00);
        expect_irq(1'b0, "T14e irq low when IER[2] = 0");
        bus_write(3'd1, 8'h04);
        expect_irq(1'b1, "T14e line status still pending after unmask (needs an LSR read)");
        expect_iir(8'hC6, "T14e IIR reports line status again");
        expect_read(3'd5, 8'hE5, "T14e LSR read");
        expect_irq(1'b0, "T14e cleared");
        // THRE: masking clears the pending flag; re-enabling with THRE=1 sets it again
        fresh(8'h03, 8'h07, 8'h02);
        expect_irq(1'b1, "T14e THRE pending");
        bus_write(3'd1, 8'h00);
        expect_irq(1'b0, "T14e irq low when IER[1] = 0");
        expect_iir(8'hC1, "T14e masked THRE not reported");
        bus_write(3'd1, 8'h02);
        expect_irq(1'b1, "T14e THRE re-raised when IER[1] is set while THRE = 1");
        expect_iir(8'hC2, "T14e THRE reported again");
        expect_iir(8'hC1, "T14e final state idle");

        check(tx_bad == 0, "no malformed frame was seen on txd");
        $display("TB_RESULT: PASS tb_uart_interrupts (T11, T12, T13, T14)");
        $finish;
    end
endmodule
