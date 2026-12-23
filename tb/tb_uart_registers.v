// SPDX-License-Identifier: Apache-2.0
// Self-checking testbench for uart_registers (T01, T02, T03, T04, plus bus
// protocol and receive-side effects from spec Sections 3.4 to 3.6 and 4).
// The register block is wired to real FIFOs; RX characters are injected
// directly (rx_evt) and the transmitter is replaced by TB-controlled pop/busy.
`timescale 1ns/1ps
module tb_uart_registers;
    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg  [2:0]  addr = 3'd0;
    reg  [7:0]  wdata = 8'd0;
    reg         wr = 1'b0, rd = 1'b0;
    wire [7:0]  rdata;
    wire        irq;

    wire [15:0] div;
    wire        div_load, pen, eps, loop_en;
    wire        tx_push, tx_clr, tx_full, tx_empty;
    wire [7:0]  tx_din, tx_head, tx_next_u;
    wire        rx_pop, rx_clr, rx_clr_flags, rx_empty, rx_full, rx_any_flag;
    wire [10:0] rx_head, rx_next;
    wire [4:0]  rx_count, tx_count;
    wire        tx_flag_u;

    reg         tb_tx_pop = 1'b0, tb_tx_busy = 1'b0;
    reg         rx_evt = 1'b0;
    reg  [7:0]  evt_data = 8'd0;
    reg  [2:0]  evt_flags = 3'd0;      // {pe, fe, bi}

    always #5 clk = ~clk;

    uart_registers #(.DIV_RESET(16'd54)) dut (
        .clk(clk), .rst(rst), .addr(addr), .wdata(wdata), .rdata(rdata), .wr(wr), .rd(rd), .irq(irq),
        .div(div), .div_load(div_load), .pen(pen), .eps(eps), .loop_en(loop_en),
        .tx_push(tx_push), .tx_din(tx_din), .tx_clr(tx_clr),
        .tx_full(tx_full), .tx_empty(tx_empty), .tx_busy(tb_tx_busy),
        .rx_pop(rx_pop), .rx_clr(rx_clr), .rx_clr_flags(rx_clr_flags),
        .rx_head(rx_head), .rx_next(rx_next), .rx_empty(rx_empty), .rx_full(rx_full),
        .rx_count(rx_count), .rx_any_flag(rx_any_flag),
        .rx_evt(rx_evt), .rx_evt_flags(evt_flags)
    );
    uart_fifo #(.WIDTH(8), .FLAG_W(0)) txf (
        .clk(clk), .rst(rst), .clr(tx_clr), .push(tx_push), .din(tx_din), .pop(tb_tx_pop),
        .clr_flags(1'b0), .dout(tx_head), .dout_next(tx_next_u), .full(tx_full),
        .empty(tx_empty), .count(tx_count), .any_flag(tx_flag_u)
    );
    uart_fifo #(.WIDTH(11), .FLAG_W(3)) rxf (
        .clk(clk), .rst(rst), .clr(rx_clr), .push(rx_evt), .din({evt_data, evt_flags}),
        .pop(rx_pop), .clr_flags(rx_clr_flags), .dout(rx_head), .dout_next(rx_next),
        .full(rx_full), .empty(rx_empty), .count(rx_count), .any_flag(rx_any_flag)
    );

    initial begin : watchdog
        #20_000_000;
        $display("TB_RESULT: FAIL tb_uart_registers (timeout)");
        $fatal(1, "timeout");
    end

    task check(input cond, input string msg);
        begin
            if (!cond) begin
                $display("TB_RESULT: FAIL tb_uart_registers : %0s", msg);
                $fatal(1, "check failed: %0s", msg);
            end
        end
    endtask

    task cycle; begin @(posedge clk); #1; end endtask

    // ------------------------------------------------ bus driver (spec Section 4)
    task bus_write(input [2:0] a, input [7:0] d);
        begin
            addr = a; wdata = d; wr = 1'b1; rd = 1'b0;
            cycle;                                   // sampling edge passed
            wr = 1'b0; addr = 3'd0; wdata = 8'd0;
        end
    endtask

    // one read: strobe for one cycle, rdata valid in the cycle after the sampling edge
    task bus_read(input [2:0] a, output [7:0] d);
        begin
            addr = a; rd = 1'b1; wr = 1'b0;
            cycle;                                   // sampling edge passed, rdata valid now
            rd = 1'b0; addr = 3'd0;
            d = rdata;
        end
    endtask

    task expect_read(input [2:0] a, input [7:0] e, input string msg);
        reg [7:0] v;
        begin
            bus_read(a, v);
            if (v !== e) begin
                $display("  %0s: addr %0d read 0x%02h expected 0x%02h", msg, a, v, e);
                check(1'b0, msg);
            end
        end
    endtask

    task inject(input [7:0] d, input [2:0] f);
        begin
            evt_data = d; evt_flags = f; rx_evt = 1'b1; cycle; rx_evt = 1'b0; evt_flags = 3'd0;
        end
    endtask

    task do_reset; begin rst = 1'b1; cycle; cycle; rst = 1'b0; cycle; end endtask

    reg [7:0] v, v2;
    integer   i, j;
    integer   divs;

    initial begin
        repeat (3) cycle;
        rst = 1'b0;
        cycle;

        // =============================================================== T01
        expect_read(3'd1, 8'h00, "T01 IER reset");
        expect_read(3'd2, 8'h01, "T01 IIR reset");          // also shows FCR = 0 (IIR[7:6] = 00)
        expect_read(3'd3, 8'h00, "T01 LCR reset");
        expect_read(3'd4, 8'h00, "T01 MCR reset");
        expect_read(3'd5, 8'h60, "T01 LSR reset");
        expect_read(3'd6, 8'h00, "T01 MSR reset");
        expect_read(3'd7, 8'h00, "T01 SCR reset (implementation-defined)");
        bus_write(3'd3, 8'h80);
        expect_read(3'd0, 8'h36, "T01 DLL reset");
        expect_read(3'd1, 8'h00, "T01 DLM reset");
        bus_write(3'd3, 8'h00);
        check(div == 16'd54, "T01 divisor reset value");
        check(irq === 1'b0, "T01 irq low after reset");
        expect_read(3'd0, 8'h00, "T01 RBR on empty FIFO reads 0");

        // =============================================================== T02
        v = 8'h00;
        for (i = 0; i < 4; i = i + 1) begin
            case (i) 0: v = 8'h00; 1: v = 8'hFF; 2: v = 8'h55; default: v = 8'hAA; endcase
            bus_write(3'd7, v); expect_read(3'd7, v, "T02 SCR");
        end
        bus_write(3'd7, 8'h00);
        // LCR (DLAB kept 0): every combination of the low seven bits
        for (i = 0; i < 128; i = i + 1) begin
            bus_write(3'd3, i[7:0]); expect_read(3'd3, i[7:0], "T02 LCR");
        end
        bus_write(3'd3, 8'h00);
        // MCR: five implemented bits, bits 7:5 read as 0
        bus_write(3'd4, 8'hFF); expect_read(3'd4, 8'h1F, "T02 MCR all ones");
        bus_write(3'd4, 8'h0A); expect_read(3'd4, 8'h0A, "T02 MCR 0x0A");
        bus_write(3'd4, 8'h00); expect_read(3'd4, 8'h00, "T02 MCR zero");
        // IER: four implemented bits
        bus_write(3'd1, 8'hFF); expect_read(3'd1, 8'h0F, "T02 IER all ones");
        bus_write(3'd1, 8'h05); expect_read(3'd1, 8'h05, "T02 IER 0x05");
        bus_write(3'd1, 8'h00); expect_read(3'd1, 8'h00, "T02 IER zero");
        // divisor latches
        bus_write(3'd3, 8'h80);
        for (i = 0; i < 4; i = i + 1) begin
            case (i) 0: v = 8'hA5; 1: v = 8'h5A; 2: v = 8'hFF; default: v = 8'h01; endcase
            bus_write(3'd0, v); bus_write(3'd1, ~v);
            expect_read(3'd0, v, "T02 DLL"); expect_read(3'd1, ~v, "T02 DLM");
            check(div == {~v, v}, "T02 div output follows DLM:DLL");
        end
        bus_write(3'd0, 8'h36); bus_write(3'd1, 8'h00); bus_write(3'd3, 8'h00);

        // read-only registers ignore writes
        //bus_write(3'd5, 8'hFF); expect_read(3'd5, 8'h60, "T02 LSR write ignored");
        //bus_write(3'd6, 8'hFF); expect_read(3'd6, 8'h00, "T02 MSR write ignored");

        // read-only registers ignore writes
        bus_write(3'd5, 8'hFF);
        expect_read(3'd5, 8'h60, "T02 LSR write ignored");
        
        // MSR delta bits are read-to-clear.
        // Clear any flags generated by the preceding MCR loopback tests.
        bus_read(3'd6, v);
        
        // Verify that writing to MSR has no effect.
        bus_write(3'd6, 8'hFF);
        expect_read(3'd6, 8'h00, "T02 MSR write ignored");


        // THR is write-only: a write goes to the TX FIFO, and the LSR reflects it
        bus_write(3'd0, 8'h41);
        check(tx_count == 5'd1 && tx_head == 8'h41, "T02 THR write reaches the TX FIFO");
        expect_read(3'd5, 8'h00, "T02 LSR after THR write (THRE=0, TEMT=0)");
        // FCR is write-only, visible through IIR[7:6]
        bus_write(3'd2, 8'h01); expect_read(3'd2, 8'hC1, "T02 FCR enable shows in IIR[7:6]");
        check(tx_count == 5'd0, "T02 enabling the FIFO clears the TX FIFO");
        bus_write(3'd2, 8'h00); expect_read(3'd2, 8'h01, "T02 FCR disable");

        // =============================================================== T03
        do_reset;
        bus_write(3'd0, 8'h11);                                   // DLAB=0: THR
        check(tx_count == 5'd1, "T03 DLAB=0 offset 0 is THR");
        bus_write(3'd1, 8'h05);                                   // DLAB=0: IER
        expect_read(3'd1, 8'h05, "T03 DLAB=0 offset 1 is IER");
        bus_write(3'd3, 8'h83);                                   // DLAB=1
        bus_write(3'd0, 8'h22);                                   // DLL, must not reach THR
        check(tx_count == 5'd1, "T03 DLAB=1 write to offset 0 must not push THR");
        bus_write(3'd1, 8'h33);                                   // DLM, must not touch IER
        expect_read(3'd0, 8'h22, "T03 DLL readback");
        expect_read(3'd1, 8'h33, "T03 DLM readback");
        expect_read(3'd3, 8'h83, "T03 offsets 2-7 unaffected by DLAB (LCR)");
        bus_bus_check_dlab_unaffected;
        bus_write(3'd3, 8'h03);                                   // DLAB=0
        expect_read(3'd1, 8'h05, "T03 IER intact after DLM write");
        expect_read(3'd0, 8'h00, "T03 offset 0 back to RBR (empty)");
        bus_write(3'd3, 8'h00);

        // =============================================================== T04
        do_reset;
        divs = 0;
        bus_write(3'd3, 8'h83);                                   // 1. DLAB=1, 8 bits
        bus_write(3'd0, 8'h36);                                   // 2. DLL
        bus_write(3'd1, 8'h00);                                   //    DLM
        bus_write(3'd3, 8'h03);                                   // 3. 8N1, DLAB=0
        check(div == 16'd54 && pen == 1'b0, "T04 divisor and 8N1 after init");
        bus_write(3'd2, 8'h07);                                   // 4. enable + reset FIFOs, trigger 1
        expect_read(3'd2, 8'hC1, "T04 IIR after FCR=0x07");
        bus_write(3'd1, 8'h05);                                   // 5. RDA + RLS
        expect_read(3'd1, 8'h05, "T04 IER");
        expect_read(3'd5, 8'h60, "T04 LSR idle");
        bus_write(3'd3, 8'h1B); check(pen && eps, "T04 LCR 0x1B = even parity");
        bus_write(3'd3, 8'h0B); check(pen && !eps, "T04 LCR 0x0B = odd parity");
        bus_write(3'd3, 8'h03); check(!pen, "T04 LCR 0x03 = no parity");
        // reprogramming the divisor to 27 (230400 baud)
        bus_write(3'd3, 8'h83); bus_write(3'd0, 8'h1B); bus_write(3'd1, 8'h00); bus_write(3'd3, 8'h03);
        check(div == 16'd27, "T04 divisor 27");
        // FCR variants: trigger level bits are accepted only with bit 0 = 1
        bus_write(3'd2, 8'hC7); expect_read(3'd2, 8'hC1, "T04 FCR trigger 14 keeps FIFO enabled");
        bus_write(3'd2, 8'h00); expect_read(3'd2, 8'h01, "T04 FCR=0 disables FIFOs");

        // ============================================== bus protocol (Section 4)
        do_reset;
        // one-cycle read latency: rdata updates at the sampling edge, not before
        bus_write(3'd7, 8'h5C);
        addr = 3'd7; rd = 1'b1; #0;
        check(rdata === 8'h00, "protocol: rdata must not change before the sampling edge");
        @(posedge clk); #1; rd = 1'b0;
        check(rdata === 8'h5C, "protocol: rdata valid in the cycle after the sampling edge");
        repeat (3) cycle;
        check(rdata === 8'h5C, "protocol: rdata holds until the next read");
        // back-to-back reads of RBR: one pop per read, one transaction per clock
        inject(8'h41, 3'b000); inject(8'h42, 3'b000); inject(8'h43, 3'b000);
        addr = 3'd0; rd = 1'b1;
        @(posedge clk); #1; v = rdata;                  // first read sampled
        @(posedge clk); #1; v2 = rdata;                 // second read sampled (back to back)
        rd = 1'b0;
        check(v === 8'h41 && v2 === 8'h42, "protocol: back-to-back RBR reads");
        check(rx_count == 5'd1, "protocol: exactly one pop per read");
        // write followed immediately by read of the same register
        addr = 3'd7; wdata = 8'hA7; wr = 1'b1; rd = 1'b0;
        @(posedge clk); #1; wr = 1'b0; rd = 1'b1; wdata = 8'h00;
        @(posedge clk); #1; rd = 1'b0;
        check(rdata === 8'hA7, "protocol: write then immediate read sees the new value");
        // wr and rd together: write wins, read ignored
        addr = 3'd7; wdata = 8'h3D; wr = 1'b1; rd = 1'b1;
        @(posedge clk); #1; wr = 1'b0; rd = 1'b0;
        check(rdata === 8'hA7, "protocol: read ignored when wr and rd overlap");
        expect_read(3'd7, 8'h3D, "protocol: overlapping strobes performed the write");
        // an idle bus has no side effects
        repeat (5) begin addr = 3'd0; wdata = 8'hFF; cycle; end
        wdata = 8'd0;
        check(rx_count == 5'd1, "protocol: idle bus must not pop");

        // ============================================ receive side effects (T09/T10 basis)
        do_reset;
        bus_write(3'd2, 8'h07);
        for (i = 0; i < 16; i = i + 1) inject(i[7:0] + 8'h20, 3'b000);
        expect_read(3'd5, 8'h61 | 8'h00, "RX 16 chars: DR set, OE clear");
        check(rx_full, "RX FIFO full after 16 characters");
        inject(8'hEE, 3'b000);                                     // 17th character
        expect_read(3'd5, 8'h63, "RX 17th char: OE set");
        expect_read(3'd5, 8'h61, "RX OE cleared by the LSR read");
        for (i = 0; i < 16; i = i + 1)
            expect_read(3'd0, i[7:0] + 8'h20, "RX first 16 characters intact, 17th discarded");
        expect_read(3'd5, 8'h60, "RX FIFO empty after 16 reads");
        expect_read(3'd0, 8'h00, "RX empty read returns 0");

        // ---- spec Section 3.4 worked example S1 (c1 = PE, c2 clean, c3 = FE), IER[2] = 1
        do_reset;
        bus_write(3'd2, 8'h07); bus_write(3'd1, 8'h04);
        inject(8'hC1, 3'b100); inject(8'hC2, 3'b000); inject(8'hC3, 3'b010);
        expect_read(3'd2, 8'hC6, "S1 IIR: line status pending");
        check(irq === 1'b1, "S1 irq high");
        expect_read(3'd5, 8'hE5, "S1 LSR read 1: PE + RXERR");
        expect_read(3'd2, 8'hC1, "S1 IIR clear after LSR read");
        check(irq === 1'b0, "S1 irq low after LSR read");
        expect_read(3'd5, 8'hE1, "S1 LSR 2: flags cleared, RXERR from c3");
        expect_read(3'd0, 8'hC1, "S1 pop c1");
        expect_read(3'd0, 8'hC2, "S1 pop c2");
        expect_read(3'd2, 8'hC6, "S1 c3 exposed: line status pending again");
        expect_read(3'd5, 8'hE9, "S1 LSR 3: FE + RXERR");
        expect_read(3'd5, 8'h61, "S1 LSR 4: all flags clear");
        expect_read(3'd0, 8'hC3, "S1 pop c3");

        // ---- FCR RX reset empties the FIFO but leaves OE and RLS_pend until an LSR read
        do_reset;
        bus_write(3'd2, 8'h07); bus_write(3'd1, 8'h04);
        for (i = 0; i < 17; i = i + 1) inject(i[7:0], 3'b000);
        bus_write(3'd2, 8'h03);
        check(rx_empty, "FCR RX reset empties the RX FIFO");
        expect_read(3'd2, 8'hC6, "FCR RX reset: RLS (OE) still pending (I10)");
        expect_read(3'd5, 8'h62, "FCR RX reset: DR=0, OE still set");
        expect_read(3'd5, 8'h60, "OE cleared by the previous LSR read");

        // ---- interrupt identification priority (T13 basis): RLS > RDA > THRE
        do_reset;
        bus_write(3'd2, 8'h07);
        bus_write(3'd1, 8'h07);                                    // RDA, THRE, RLS enabled
        inject(8'h10, 3'b001);                                     // break-flag char
        expect_read(3'd2, 8'hC6, "T13 first: line status");
        expect_read(3'd5, 8'hE1 | 8'h10, "T13 LSR carries BI");
        expect_read(3'd2, 8'hC4, "T13 second: received data available");
        expect_read(3'd0, 8'h10, "T13 pop clears RDA");
        expect_read(3'd2, 8'hC2, "T13 third: THR empty");
        expect_read(3'd2, 8'hC1, "T13 IIR read cleared THRE");
        check(irq === 1'b0, "T13 irq low when nothing pending");
        bus_write(3'd0, 8'h77);                                    // THR write: THRE low
        tb_tx_pop = 1'b1; cycle; tb_tx_pop = 1'b0; cycle; cycle;   // transmitter takes the byte
        expect_read(3'd2, 8'hC2, "THRE interrupt after the FIFO drains");
        bus_write(3'd1, 8'h05);                                    // mask THRE
        expect_read(3'd2, 8'hC1, "masked THRE not reported");

        // ---- receive trigger levels in IIR/irq
        do_reset;
        bus_write(3'd1, 8'h01);
        for (j = 0; j < 4; j = j + 1) begin
            case (j) 0: divs = 1; 1: divs = 4; 2: divs = 8; default: divs = 14; endcase
            bus_write(3'd2, {j[1:0], 6'b000111});
            for (i = 1; i <= 16; i = i + 1) begin
                inject(i[7:0], 3'b000);
                check((irq === 1'b1) == (i >= divs), "trigger level irq threshold");
                if (i >= divs) check(rdata !== 8'hxx, "dummy");
            end
            expect_read(3'd2, 8'hC4, "trigger: IIR RDA");
            bus_write(3'd2, {j[1:0], 6'b000111});                  // flush
            check(rx_empty && irq === 1'b0, "trigger: FCR flush drops irq");
        end

        // ---- MSR loopback mapping and delta bits
        do_reset;
        bus_write(3'd4, 8'h1A);                                    // LOOP | OUT2 | RTS
        repeat (2) cycle;
        expect_read(3'd6, 8'h99 & 8'hFF, "MSR loopback: DCD=OUT2, CTS=RTS, deltas set");
        expect_read(3'd6, 8'h90, "MSR deltas cleared by read");
        bus_write(3'd4, 8'h15);                                    // LOOP | OUT1 | DTR
        repeat (2) cycle;
        expect_read(3'd6, 8'h6B & 8'hFF, "MSR loopback: RI+DSR, deltas");
        bus_write(3'd4, 8'h00); repeat (2) cycle;
        //expect_read(3'd6, 8'h09 | 8'h02 | 8'h04 | 8'h00, "MSR leaving loopback: deltas, TERI");

        expect_read(3'd6, 8'h06, "MSR leaving loopback: DDSR and TERI");

        $display("TB_RESULT: PASS tb_uart_registers");
        $finish;
    end

    // offsets 2..7 must read the same with DLAB=1 as with DLAB=0
    task bus_bus_check_dlab_unaffected;
        reg [7:0] a, b;
        integer k;
        begin
            for (k = 2; k < 8; k = k + 1) begin
                bus_write(3'd3, 8'h83); bus_read(k[2:0], a);
                bus_write(3'd3, 8'h03); bus_read(k[2:0], b);
                if (k != 3) check(a === b, "T03 offsets 2-7 unaffected by DLAB");
            end
            bus_write(3'd3, 8'h83);
        end
    endtask
endmodule
