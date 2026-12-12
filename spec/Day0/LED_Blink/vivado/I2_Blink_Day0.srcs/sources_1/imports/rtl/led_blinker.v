
`timescale 1ns / 1ps

module led_blinker #(
    parameter integer HALF_PERIOD_CYCLES = 25000000
)(
    input  wire clk,
    input  wire rst,
    output reg  led
);

    // Counter width, with a minimum of 1 bit
    localparam integer COUNTER_WIDTH =
        (HALF_PERIOD_CYCLES <= 1) ? 1 :
        $clog2(HALF_PERIOD_CYCLES);

    reg [COUNTER_WIDTH-1:0] counter;

    always @(posedge clk) begin
        if (rst) begin
            counter <= 0;
            led     <= 0;
        end
        else begin
            if (counter == HALF_PERIOD_CYCLES - 1) begin
                counter <= 0;
                led     <= ~led;
            end
            else begin
                counter <= counter + 1'b1;
            end
        end
    end

endmodule
