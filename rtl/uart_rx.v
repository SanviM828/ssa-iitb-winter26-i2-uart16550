// SPDX-License-Identifier: Apache-2.0
// -----------------------------------------------------------------------------
// uart_rx: 8-bit receiver, LSB first, none/even/odd parity, one stop bit.
//   * rxd_in passes a two-flop synchroniser first.
//   * Start bit: detected on the first tick16 with the line low (= tick 1 of
//     the bit); the start bit is re-checked at tick 8 (middle) and every later
//     bit is sampled 16 ticks after the previous sample (middle of the bit).
//   * Parity error : parity bit differs from the expected value.
//   * Framing error: stop bit sampled 0.  The entry is pushed with FE=1 and the
//     receiver waits for the line to return high before looking for a new start
//     bit (same wait as break).  NOTE: the datasheet (8.6.3) says the UART
//     "assumes the framing error was due to the next start bit"; re-using the
//     low stop level as a start bit would, with ideal host timing, validate a
//     false start and emit a spurious 0xFF character, so this core resynchronises
//     on the next high-to-low edge instead (assumption A1 in sim/README.md).
//   * Break        : start, data, parity (if enabled) and stop all sampled 0.
//     One all-zero entry is produced with BI=1 (and FE=1, spec I4, PE evaluated
//     normally); same wait for the line to return high.
//   * `valid` is a one-clock pulse; data/pe/fe/bi are valid in that cycle.
// -----------------------------------------------------------------------------
module uart_rx (
    input  wire       clk,
    input  wire       rst,
    input  wire       tick16,
    input  wire       rxd_in,
    input  wire       pen,
    input  wire       eps,          // 1 = even parity
    output reg        valid,
    output reg  [7:0] data,
    output reg        pe,
    output reg        fe,
    output reg        bi
);
    localparam [2:0] S_IDLE = 3'd0, S_START = 3'd1, S_DATA = 3'd2,
                     S_PARITY = 3'd3, S_STOP = 3'd4, S_BREAK = 3'd5;

    // two-flop synchroniser (idle level = 1)
    reg sync1, sync2;
    always @(posedge clk) begin
        if (rst) begin
            sync1 <= 1'b1;
            sync2 <= 1'b1;
        end else begin
            sync1 <= rxd_in;
            sync2 <= sync1;
        end
    end
    wire rx = sync2;

    reg [2:0] state;
    reg [3:0] tcnt;         // ticks since the last sample point
    reg [2:0] bitcnt;
    reg [7:0] sh;
    reg       pbit;
    reg       pe_r;
    reg       pen_r, eps_r;

    wire samp = tick16 && (tcnt == 4'd15);       // sample point for DATA/PARITY/STOP
    wire [7:0] sh_full = {rx, sh[7:1]};          // shift register after the current sample
    wire is_break = (sh == 8'h00) && (!pen_r || !pbit);

    always @(posedge clk) begin
        if (rst) begin
            state  <= S_IDLE;
            tcnt   <= 4'd0;
            bitcnt <= 3'd0;
            sh     <= 8'd0;
            pbit   <= 1'b0;
            pe_r   <= 1'b0;
            pen_r  <= 1'b0;
            eps_r  <= 1'b0;
            valid  <= 1'b0;
            data   <= 8'd0;
            pe     <= 1'b0;
            fe     <= 1'b0;
            bi     <= 1'b0;
        end else begin
            valid <= 1'b0;
            case (state)
                S_IDLE: if (tick16 && !rx) begin
                    state <= S_START;
                    tcnt  <= 4'd1;                 // this tick is tick 1
                    pen_r <= pen;
                    eps_r <= eps;
                end

                S_START: if (tick16) begin
                    if (tcnt == 4'd7) begin        // tick 8: middle of start bit
                        if (!rx) begin
                            state  <= S_DATA;
                            tcnt   <= 4'd0;
                            bitcnt <= 3'd0;
                        end else begin
                            state <= S_IDLE;       // false start
                        end
                    end else begin
                        tcnt <= tcnt + 4'd1;
                    end
                end

                S_DATA: if (tick16) begin
                    tcnt <= tcnt + 4'd1;
                    if (tcnt == 4'd15) begin
                        sh <= sh_full;
                        if (bitcnt == 3'd7) begin
                            if (pen_r) begin
                                state <= S_PARITY;
                            end else begin
                                state <= S_STOP;
                                pe_r  <= 1'b0;
                                pbit  <= 1'b0;
                            end
                        end else begin
                            bitcnt <= bitcnt + 3'd1;
                        end
                    end
                end

                S_PARITY: if (tick16) begin
                    tcnt <= tcnt + 4'd1;
                    if (tcnt == 4'd15) begin
                        pbit  <= rx;
                        // even: parity bit must equal ^data; odd: ~^data
                        pe_r  <= (rx != ((^sh) ^ ~eps_r));
                        state <= S_STOP;
                    end
                end

                S_STOP: if (tick16) begin
                    tcnt <= tcnt + 4'd1;
                    if (tcnt == 4'd15) begin
                        valid <= 1'b1;
                        data  <= sh;
                        pe    <= pe_r;
                        if (rx) begin                  // good stop bit
                            fe    <= 1'b0;
                            bi    <= 1'b0;
                            state <= S_IDLE;
                        end else if (is_break) begin   // break: one zero entry
                            fe    <= 1'b1;
                            bi    <= 1'b1;
                            state <= S_BREAK;
                        end else begin                 // framing error
                            fe    <= 1'b1;
                            bi    <= 1'b0;
                            state <= S_BREAK;          // wait for marking level
                        end
                    end
                end

                S_BREAK: if (rx) state <= S_IDLE;      // line high again: search for a start bit

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
