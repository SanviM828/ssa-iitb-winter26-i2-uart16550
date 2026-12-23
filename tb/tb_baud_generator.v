// SPDX-License-Identifier: Apache-2.0
// Self-checking testbench for baud_generator (supports T05/T06 timing basis).
`timescale 1ns/1ps
module tb_baud_generator;
    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg  [15:0] div = 16'd54;
    reg         div_load = 1'b0;
    wire        tick16;
    integer     cyc = 0;

    baud_generator dut (.clk(clk), .rst(rst), .div(div), .div_load(div_load), .tick16(tick16));

    always #5 clk = ~clk;                       // 100 MHz
    always @(posedge clk) cyc <= cyc + 1;

    initial begin : watchdog
        #50_000_000;
        $display("TB_RESULT: FAIL tb_baud_generator (timeout)");
        $fatal(1, "timeout");
    end

    // advance one clock and move 1 ns past the edge (inputs are driven here, outputs sampled here)
    task cycle; begin @(posedge clk); #1; end endtask

    task check(input cond, input string msg);
        begin
            if (!cond) begin
                $display("TB_RESULT: FAIL tb_baud_generator : %0s", msg);
                $fatal(1, "check failed: %0s", msg);
            end
        end
    endtask

    // Measure `n` consecutive tick periods (in clocks) and the pulse width.
    integer last, per, k, widthcnt;
    task measure(input integer expect_div, input integer n);
        begin
            last = -1;
            k = 0;
            while (k < n) begin
                cycle;
                if (tick16) begin
                    if (last >= 0) begin
                        per = cyc - last;
                        check(per == expect_div, "tick period != divisor");
                        k = k + 1;
                    end
                    last = cyc;
                    // pulse must be exactly one clock wide when div > 1
                    if (expect_div > 1) begin
                        cycle;
                        check(!tick16, "tick wider than one clock");
                    end
                end
            end
        end
    endtask

    integer t_load, t_tick;
    initial begin
        repeat (4) cycle;
        rst = 1'b0;

        // T05/T06 basis: divisor 54 (115200 baud @100 MHz) -> a tick every 54 clocks
        div = 16'd54;  div_load = 1'b1; cycle; div_load = 1'b0;
        measure(54, 20);

        // divisor 27 (230400 baud)
        div = 16'd27;  div_load = 1'b1; cycle; div_load = 1'b0;
        measure(27, 20);

        // divisor 7 (921600 baud, stretch) and the fast simulation divisor 2
        div = 16'd7;   div_load = 1'b1; cycle; div_load = 1'b0;
        measure(7, 20);
        div = 16'd2;   div_load = 1'b1; cycle; div_load = 1'b0;
        measure(2, 20);

        // divisor 1: a tick in every cycle (after the first)
        div = 16'd1;   div_load = 1'b1; cycle; div_load = 1'b0;
        repeat (3) cycle;
        for (k = 0; k < 50; k = k + 1) begin
            cycle;
            check(tick16 === 1'b1, "div=1 must tick every clock");
        end

        // divisor 0 is reserved: no ticks
        div = 16'd0;   div_load = 1'b1; cycle; div_load = 1'b0;
        for (k = 0; k < 1000; k = k + 1) begin
            cycle;
            check(tick16 === 1'b0, "div=0 must not tick");
        end

        // 16-bit divisor (DLM used): 0x0102 = 258
        div = 16'h0102; div_load = 1'b1; cycle; div_load = 1'b0;
        measure(258, 4);

        // div_load restarts the phase: first tick appears div clocks after
        // the sampling edge of the load strobe
        div = 16'd10;  div_load = 1'b1; cycle; div_load = 1'b0;
        repeat (23) cycle;             // somewhere inside a period
        div_load = 1'b1; cycle; t_load = cyc; div_load = 1'b0;
        t_tick = -1;
        while (t_tick < 0) begin
            cycle;
            if (tick16) t_tick = cyc;
        end
        check((t_tick - t_load) == 10, "tick must follow load by exactly div clocks");

        // synchronous reset stops the ticks and restarts
        rst = 1'b1; cycle; rst = 1'b0;
        check(tick16 === 1'b0, "tick must be low during reset");

        $display("TB_RESULT: PASS tb_baud_generator");
        $finish;
    end
endmodule
