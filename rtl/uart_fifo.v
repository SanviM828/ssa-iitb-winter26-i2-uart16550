// SPDX-License-Identifier: Apache-2.0
// -----------------------------------------------------------------------------
// uart_fifo: 16-entry synchronous FIFO with first-word-fall-through output.
//   * `push` when full and `pop` when empty are ignored (the caller flags
//     overrun / discards the byte; spec I2 and Section 3.4).
//   * push and pop in the same cycle are both performed (when legal).
//     A push into a FULL fifo is always rejected, even with a simultaneous pop.
//   * `clr` flushes the FIFO (priority over push/pop).
//   * FLAG_W > 0 marks the low FLAG_W bits of each entry as error flags
//     (RX: {pe, fe, bi}).  clr_flags clears the flags of the head entry; a
//     popped entry loses its flags; `any_flag` is the OR of all stored flags
//     (used for LSR[7]).
//   * dout_next is the entry behind the head (used to detect an "exposed"
//     errored head after a pop).
// -----------------------------------------------------------------------------
module uart_fifo #(
    parameter WIDTH  = 8,
    parameter FLAG_W = 0
) (
    input  wire             clk,
    input  wire             rst,
    input  wire             clr,
    input  wire             push,
    input  wire [WIDTH-1:0] din,
    input  wire             pop,
    input  wire             clr_flags,
    output wire [WIDTH-1:0] dout,
    output wire [WIDTH-1:0] dout_next,
    output wire             full,
    output wire             empty,
    output wire [4:0]       count,
    output wire             any_flag
);
    localparam DEPTH = 16;
    localparam [WIDTH-1:0] FMASK = (FLAG_W == 0) ? {WIDTH{1'b0}}
                                                 : ({WIDTH{1'b1}} >> (WIDTH - FLAG_W));

    reg [WIDTH-1:0] mem [0:DEPTH-1];
    reg [3:0]       rptr, wptr;
    reg [4:0]       cnt;
    reg [DEPTH-1:0] fl;                 // per-entry "has an error flag"

    assign full      = (cnt == 5'd16);
    assign empty     = (cnt == 5'd0);
    assign count     = cnt;
    assign dout      = mem[rptr];
    assign dout_next = mem[rptr + 4'd1];
    assign any_flag  = |fl;

    wire do_push = push & ~full;
    wire do_pop  = pop  & ~empty;

    integer i;
    initial for (i = 0; i < DEPTH; i = i + 1) mem[i] = {WIDTH{1'b0}};

    always @(posedge clk) begin
        if (rst || clr) begin
            rptr <= 4'd0;
            wptr <= 4'd0;
            cnt  <= 5'd0;
            fl   <= {DEPTH{1'b0}};
        end else begin
            if (do_push) begin
                mem[wptr] <= din;
                fl[wptr]  <= |(din & FMASK);
                wptr      <= wptr + 4'd1;
            end
            if (do_pop) begin
                rptr     <= rptr + 4'd1;
                fl[rptr] <= 1'b0;
            end else if (clr_flags && !empty) begin
                mem[rptr] <= mem[rptr] & ~FMASK;
                fl[rptr]  <= 1'b0;
            end
            case ({do_push, do_pop})
                2'b10:   cnt <= cnt + 5'd1;
                2'b01:   cnt <= cnt - 5'd1;
                default: cnt <= cnt;
            endcase
        end
    end
endmodule
