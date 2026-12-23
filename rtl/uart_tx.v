// SPDX-License-Identifier: Apache-2.0
// -----------------------------------------------------------------------------
// uart_tx: 8-bit transmitter, LSB first, none/even/odd parity, one stop bit.
//   Every bit lasts exactly 16 tick16 pulses.  A byte is taken from the TX FIFO
//   (tx_pop) on a tick16 boundary, either when idle or on the last tick of the
//   stop bit, so back-to-back characters have no idle gap (spec I5).
//   pen/eps are sampled when a frame starts (spec D3: STB/STICK/BREAK ignored).
//   eps = 1 selects even parity, eps = 0 odd parity.
// -----------------------------------------------------------------------------
module uart_tx (
    input  wire       clk,
    input  wire       rst,
    input  wire       tick16,
    input  wire       pen,
    input  wire       eps,
    input  wire       tx_valid,     // TX FIFO not empty
    input  wire [7:0] tx_data,      // TX FIFO head
    output wire       tx_pop,       // pop the FIFO (one-clock pulse)
    output reg        txd,
    output wire       busy          // shift register occupied (for LSR.TEMT)
);
    localparam [2:0] S_IDLE = 3'd0, S_START = 3'd1, S_DATA = 3'd2,
                     S_PARITY = 3'd3, S_STOP = 3'd4;

    reg [2:0] state;
    reg [3:0] tcnt;         // ticks within the current bit
    reg [2:0] bitcnt;
    reg [7:0] sh;
    reg       par_bit;
    reg       pen_r;

    wire bit_end = tick16 && (tcnt == 4'd15);
    wire load    = tick16 && tx_valid &&
                   ((state == S_IDLE) || (state == S_STOP && tcnt == 4'd15));

    assign tx_pop = load;
    assign busy   = (state != S_IDLE);

    always @(posedge clk) begin
        if (rst) begin
            state   <= S_IDLE;
            txd     <= 1'b1;
            tcnt    <= 4'd0;
            bitcnt  <= 3'd0;
            sh      <= 8'd0;
            par_bit <= 1'b0;
            pen_r   <= 1'b0;
        end else if (load) begin
            // start bit begins in the cycle after this tick
            sh      <= tx_data;
            par_bit <= (^tx_data) ^ ~eps;     // even: ^d, odd: ~^d
            pen_r   <= pen;
            txd     <= 1'b0;
            state   <= S_START;
            tcnt    <= 4'd0;
        end else if (tick16 && state != S_IDLE) begin
            tcnt <= tcnt + 4'd1;              // wraps 15 -> 0
            if (bit_end) begin
                case (state)
                    S_START: begin
                        state  <= S_DATA;
                        txd    <= sh[0];
                        sh     <= {1'b0, sh[7:1]};
                        bitcnt <= 3'd0;
                    end
                    S_DATA: begin
                        if (bitcnt == 3'd7) begin
                            state <= pen_r ? S_PARITY : S_STOP;
                            txd   <= pen_r ? par_bit : 1'b1;
                        end else begin
                            bitcnt <= bitcnt + 3'd1;
                            txd    <= sh[0];
                            sh     <= {1'b0, sh[7:1]};
                        end
                    end
                    S_PARITY: begin
                        state <= S_STOP;
                        txd   <= 1'b1;
                    end
                    default: state <= S_IDLE;   // S_STOP, no new byte
                endcase
            end
        end
    end
endmodule
