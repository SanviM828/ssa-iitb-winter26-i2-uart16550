`timescale 1ns / 1ps

module tb_led_blinker;

reg clk;
    reg rst;
    wire led;

// Instantiate DUT (Device Under Test)
    led_blinker #(
        .HALF_PERIOD_CYCLES(4)
    ) dut (
        .clk(clk),
        .rst(rst),
        .led(led)
    );

// Generate 10 ns clock period
    initial begin
        clk = 0;
        forever #5 clk = ~clk;
    end

initial begin
        $dumpfile("led_blinker.vcd");
        $dumpvars(0, tb_led_blinker);

// Apply reset
        rst = 1;
        repeat (2) @(negedge clk);

if (led !== 1'b0)
            $fatal(1, "FAIL: LED should be OFF during reset");

        rst = 0;

// LED must remain OFF for first 3 cycles
        repeat (3) @(negedge clk);

if (led !== 1'b0)
            $fatal(1, "FAIL: LED toggled too early");

// Fourth cycle: LED should turn ON
        @(negedge clk);

if (led !== 1'b1)
            $fatal(1, "FAIL: LED did not turn ON");

        $display("PASS: LED turned ON at expected cycle");

// Next four cycles: LED should turn OFF
        repeat (4) @(negedge clk);

if (led !== 1'b0)
            $fatal(1, "FAIL: LED did not turn OFF");

        $display("PASS: LED turned OFF at expected cycle");

// Next four cycles: LED should turn ON again
        repeat (4) @(negedge clk);

if (led !== 1'b1)
            $fatal(1, "FAIL: LED did not turn ON again");

        $display("PASS: LED toggling verified");

$display("================================");
        $display("ALL LED BLINKER TESTS PASSED");
        $display("================================");

$finish;
    end

// Safety timeout
    initial begin
        #500;
        $fatal(1, "FAIL: Simulation timeout");
    end

endmodule
