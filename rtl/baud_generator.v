// SPDX-License-Identifier: Apache-2.0
// -----------------------------------------------------------------------------
// baud_generator: 16x tick enable for the 16550-style UART.
//   tick16 is a one-clock pulse every `div` clocks, so
//   baud = CLK_HZ / (16 * div)   (spec Section 5.1).
//   * div == 0 is reserved: no ticks are produced (spec I3).
//   * div_load (a write to DLL or DLM) restarts the phase (datasheet 8.5.1).
//   * Clock enable only; no derived clock.
// -----------------------------------------------------------------------------
module baud_generator (
    input  wire        clk,
    input  wire        rst,        // synchronous, active high
    input  wire [15:0] div,        // {DLM, DLL}
    input  wire        div_load,   // restart counter
    output reg         tick16
);
    reg  [15:0] cnt;
    wire [15:0] div_m1 = div - 16'd1;

    always @(posedge clk) begin
        if (rst || div_load || (div == 16'd0)) begin
            cnt    <= 16'd0;
            tick16 <= 1'b0;
        end else if (cnt >= div_m1) begin     // ">=" tolerates a lowered divisor
            cnt    <= 16'd0;
            tick16 <= 1'b1;
        end else begin
            cnt    <= cnt + 16'd1;
            tick16 <= 1'b0;
        end
    end
endmodule
