// SPDX-License-Identifier: Apache-2.0
// Self-checking testbench for uart_rx (T06 reception, T07 parity, T08 framing/break).
// A host model drives rxd with exact bit times; every `valid` pulse is checked
// against the expected data and error flags.
`timescale 1ns/1ps
module tb_uart_rx;
    localparam DIV = 4;
    localparam BIT = 16 * DIV;

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg         rxd = 1'b1;
    reg         pen = 1'b0, eps = 1'b0;
    wire        tick16, valid, pe, fe, bi;
    wire [7:0]  data;

    baud_generator bg (.clk(clk), .rst(rst), .div(16'd4), .div_load(1'b0), .tick16(tick16));
    uart_rx dut (.clk(clk), .rst(rst), .tick16(tick16), .rxd_in(rxd), .pen(pen), .eps(eps),
                 .valid(valid), .data(data), .pe(pe), .fe(fe), .bi(bi));

    always #5 clk = ~clk;

    initial begin : watchdog
        #50_000_000;
        $display("TB_RESULT: FAIL tb_uart_rx (timeout)");
        $fatal(1, "timeout");
    end

    task check(input cond, input string msg);
        begin
            if (!cond) begin
                $display("TB_RESULT: FAIL tb_uart_rx : %0s", msg);
                $fatal(1, "check failed: %0s", msg);
            end
        end
    endtask
    task cycle; begin @(posedge clk); #1; end endtask

    // ---- scoreboard: collect every received entry
    reg [7:0] g_data [0:255];
    reg       g_pe [0:255], g_fe [0:255], g_bi [0:255];
    integer   ng = 0;
    always @(posedge clk) if (valid) begin
        g_data[ng % 256] <= data; g_pe[ng % 256] <= pe;
        g_fe[ng % 256]   <= fe;   g_bi[ng % 256] <= bi;
        ng <= ng + 1;
    end

    // ---- host: send one frame. par_mode: 0 none, 1 even, 2 odd.
    // bad_par flips the parity bit; stop_lvl is the level of the stop bit.
    task send(input [7:0] d, input integer par_mode, input bad_par, input stop_lvl);
        integer b;
        reg p;
        begin
            rxd = 1'b0; repeat (BIT) cycle;                    // start
            for (b = 0; b < 8; b = b + 1) begin
                rxd = d[b]; repeat (BIT) cycle;
            end
            if (par_mode != 0) begin
                p = (par_mode == 1) ? (^d) : ~(^d);
                if (bad_par) p = ~p;
                rxd = p; repeat (BIT) cycle;
            end
            rxd = stop_lvl; repeat (BIT) cycle;                // stop
            rxd = 1'b1;
        end
    endtask

    // expect entry number idx
    task expect_entry(input integer idx, input [7:0] d, input e_pe, input e_fe, input e_bi, input string msg);
        begin
            check(g_data[idx % 256] === d, {msg, ": data"});
            check(g_pe[idx % 256] === e_pe, {msg, ": PE"});
            check(g_fe[idx % 256] === e_fe, {msg, ": FE"});
            check(g_bi[idx % 256] === e_bi, {msg, ": BI"});
        end
    endtask

    integer i, base, ph;
    reg [7:0] vec [0:7];
    initial begin
        vec[0] = 8'h55; vec[1] = 8'hA3; vec[2] = 8'h00; vec[3] = 8'hFF;
        vec[4] = 8'h01; vec[5] = 8'h80; vec[6] = 8'h7E; vec[7] = 8'h96;
        repeat (4) cycle;
        rst = 1'b0;
        repeat (20) cycle;

        // ---- T06: plain 8N1 reception (including 0x00 and 0xFF)
        pen = 0; eps = 0; base = ng;
        for (i = 0; i < 8; i = i + 1) begin
            send(vec[i], 0, 0, 1);
            repeat (3) cycle;
        end
        repeat (BIT) cycle;
        check(ng - base == 8, "T06: expected 8 received characters");
        for (i = 0; i < 8; i = i + 1)
            expect_entry(base + i, vec[i], 0, 0, 0, "T06 8N1");

        // ---- T06: back-to-back frames with no idle time between them
        base = ng;
        for (i = 0; i < 8; i = i + 1) send(vec[i], 0, 0, 1);
        repeat (BIT) cycle;
        check(ng - base == 8, "T06: back-to-back count");
        for (i = 0; i < 8; i = i + 1)
            expect_entry(base + i, vec[i], 0, 0, 0, "T06 b2b");

        // ---- T06: start-edge phase independence (shift the frame by 0..55 clocks)
        base = ng;
        for (ph = 0; ph < 56; ph = ph + 7) begin
            repeat (ph) cycle;
            send(8'hB4 ^ ph[7:0], 0, 0, 1);
            repeat (BIT) cycle;
        end
        check(ng - base == 8, "T06: phase sweep count");
        for (i = 0; i < 8; i = i + 1)
            expect_entry(base + i, 8'hB4 ^ (i * 7), 0, 0, 0, "T06 phase sweep");

        // ---- T07: even parity, good then bad
        pen = 1; eps = 1; base = ng;
        for (i = 0; i < 8; i = i + 1) begin
            send(vec[i], 1, 0, 1); repeat (4) cycle;
            send(vec[i], 1, 1, 1); repeat (4) cycle;
        end
        repeat (BIT) cycle;
        check(ng - base == 16, "T07 even: count");
        for (i = 0; i < 8; i = i + 1) begin
            expect_entry(base + 2*i,     vec[i], 0, 0, 0, "T07 even good");
            expect_entry(base + 2*i + 1, vec[i], 1, 0, 0, "T07 even bad");
        end
        // ---- T07: odd parity, good then bad
        pen = 1; eps = 0; base = ng;
        for (i = 0; i < 8; i = i + 1) begin
            send(vec[i], 2, 0, 1); repeat (4) cycle;
            send(vec[i], 2, 1, 1); repeat (4) cycle;
        end
        repeat (BIT) cycle;
        check(ng - base == 16, "T07 odd: count");
        for (i = 0; i < 8; i = i + 1) begin
            expect_entry(base + 2*i,     vec[i], 0, 0, 0, "T07 odd good");
            expect_entry(base + 2*i + 1, vec[i], 1, 0, 0, "T07 odd bad");
        end
        // parity enabled but not even/odd mismatch: an even-parity frame seen by an odd receiver
        base = ng;
        send(8'h01, 1, 0, 1); repeat (BIT) cycle;       // even frame, odd receiver
        check(ng - base == 1, "T07 mismatch count");
        expect_entry(base, 8'h01, 1, 0, 0, "T07 even frame at odd receiver");

        // ---- T08: framing error (stop bit low, parity disabled)
        pen = 0; eps = 0; base = ng;
        send(8'h5A, 0, 0, 0);                            // stop bit = 0
        repeat (2 * BIT) cycle;                          // line idle high afterwards
        check(ng - base == 1, "T08 FE: exactly one entry expected (no spurious char)");
        expect_entry(base, 8'h5A, 0, 1, 0, "T08 FE");
        // receiver recovers: next good frame arrives normally
        send(8'hC6, 0, 0, 1); repeat (BIT) cycle;
        check(ng - base == 2, "T08 FE: recovery frame missing");
        expect_entry(base + 1, 8'hC6, 0, 0, 0, "T08 after FE");
        // framing error with parity enabled
        pen = 1; eps = 1; base = ng;
        send(8'h33, 1, 0, 0); repeat (2 * BIT) cycle;
        check(ng - base == 1, "T08 FE+parity count");
        expect_entry(base, 8'h33, 0, 1, 0, "T08 FE with parity");
        send(8'h44, 1, 0, 1); repeat (BIT) cycle;
        expect_entry(base + 1, 8'h44, 0, 0, 0, "T08 after FE with parity");

        // ---- T08: break (line low longer than a full character), parity off
        pen = 0; eps = 0; base = ng;
        rxd = 1'b0; repeat (30 * BIT) cycle; rxd = 1'b1;
        repeat (2 * BIT) cycle;
        check(ng - base == 1, "T08 break: exactly one zero entry expected");
        expect_entry(base, 8'h00, 0, 1, 1, "T08 break");
        // a normal character after the break is received correctly
        send(8'h6B, 0, 0, 1); repeat (BIT) cycle;
        check(ng - base == 2, "T08 after break: character missing");
        expect_entry(base + 1, 8'h6B, 0, 0, 0, "T08 after break");

        // ---- T08: break with parity enabled (even: parity of 0 is 0 -> PE=0; odd -> PE=1)
        pen = 1; eps = 1; base = ng;
        rxd = 1'b0; repeat (30 * BIT) cycle; rxd = 1'b1; repeat (2 * BIT) cycle;
        check(ng - base == 1, "T08 break even: one entry");
        expect_entry(base, 8'h00, 0, 1, 1, "T08 break (even parity)");
        pen = 1; eps = 0; base = ng;
        rxd = 1'b0; repeat (30 * BIT) cycle; rxd = 1'b1; repeat (2 * BIT) cycle;
        check(ng - base == 1, "T08 break odd: one entry");
        expect_entry(base, 8'h00, 1, 1, 1, "T08 break (odd parity)");

        // ---- a 0x00 frame with a good stop bit is NOT a break
        pen = 0; eps = 0; base = ng;
        send(8'h00, 0, 0, 1); repeat (BIT) cycle;
        expect_entry(base, 8'h00, 0, 0, 0, "0x00 with valid stop bit");

        // ---- glitch shorter than half a start bit is rejected (false start)
        base = ng;
        rxd = 1'b0; repeat (BIT / 4) cycle; rxd = 1'b1; repeat (3 * BIT) cycle;
        check(ng == base, "false start must not produce a character");
        send(8'hE1, 0, 0, 1); repeat (BIT) cycle;
        expect_entry(base, 8'hE1, 0, 0, 0, "frame after glitch");

        $display("TB_RESULT: PASS tb_uart_rx");
        $finish;
    end
endmodule
