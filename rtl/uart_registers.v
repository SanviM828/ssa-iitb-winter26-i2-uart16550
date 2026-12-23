// SPDX-License-Identifier: Apache-2.0
// -----------------------------------------------------------------------------
// uart_registers: 16550 register block, interrupt logic and bus interface
// (spec Sections 3 and 4).
//   Bus: synchronous, one transaction per clock.  The sampling edge is the
//   rising edge that ends the cycle in which wr/rd is high.
//     write: register/side effect updated at the sampling edge.
//     read : rdata <= register value from BEFORE the edge, side effects at the
//            same edge; rdata valid in the next cycle (one-cycle latency).
//     wr and rd together: write wins, read ignored (I9).
//   The FIFOs live in the top level; this block drives their push/pop/clear
//   controls combinationally from the bus strobes so the effect lands on the
//   sampling edge.
// -----------------------------------------------------------------------------
module uart_registers #(
    parameter [15:0] DIV_RESET = 16'd54
) (
    input  wire        clk,
    input  wire        rst,
    // register bus
    input  wire [2:0]  addr,
    input  wire [7:0]  wdata,
    output reg  [7:0]  rdata,
    input  wire        wr,
    input  wire        rd,
    output wire        irq,
    // baud generator
    output wire [15:0] div,
    output wire        div_load,
    // line configuration / loopback
    output wire        pen,
    output wire        eps,
    output wire        loop_en,
    // TX FIFO / transmitter status
    output wire        tx_push,
    output wire [7:0]  tx_din,
    output wire        tx_clr,
    input  wire        tx_full,
    input  wire        tx_empty,
    input  wire        tx_busy,
    // RX FIFO
    output wire        rx_pop,
    output wire        rx_clr,
    output wire        rx_clr_flags,
    input  wire [10:0] rx_head,         // {data[7:0], pe, fe, bi}
    input  wire [10:0] rx_next,         // entry behind the head
    input  wire        rx_empty,
    input  wire        rx_full,
    input  wire [4:0]  rx_count,
    input  wire        rx_any_flag,
    // receiver event (one clock): a character completed
    input  wire        rx_evt,
    input  wire [2:0]  rx_evt_flags
);
    // ---------------------------------------------------------------- state
    reg [7:0] dll, dlm;
    reg [3:0] ier;
    reg       fcr0;
    reg [1:0] rxtrig;
    reg [7:0] lcr;
    reg [4:0] mcr;
    reg [7:0] scr;
    reg       oe;
    reg       rls_pend, thre_pend;
    reg       thre_q;
    reg [3:0] eff_q;
    reg       dcts, ddsr, teri, ddcd;

    wire dlab = lcr[7];

    // ------------------------------------------------------- bus decoding
    wire wr_en = wr;
    wire rd_en = rd & ~wr;                      // write wins (I9)

    wire w_thr = wr_en && (addr == 3'd0) && !dlab;
    wire w_dll = wr_en && (addr == 3'd0) &&  dlab;
    wire w_dlm = wr_en && (addr == 3'd1) &&  dlab;
    wire w_ier = wr_en && (addr == 3'd1) && !dlab;
    wire w_fcr = wr_en && (addr == 3'd2);
    wire w_lcr = wr_en && (addr == 3'd3);
    wire w_mcr = wr_en && (addr == 3'd4);
    wire w_scr = wr_en && (addr == 3'd7);

    wire r_rbr = rd_en && (addr == 3'd0) && !dlab;
    wire r_iir = rd_en && (addr == 3'd2);
    wire r_lsr = rd_en && (addr == 3'd5);
    wire r_msr = rd_en && (addr == 3'd6);

    // ------------------------------------------------- outputs to datapath
    assign div      = {dlm, dll};
    assign div_load = w_dll | w_dlm;
    assign pen      = lcr[3];
    assign eps      = lcr[4];
    assign loop_en  = mcr[4];

    assign tx_push = w_thr;                     // FIFO ignores a push when full (I2)
    assign tx_din  = wdata;
    wire fcr_chg   = w_fcr && (wdata[0] != fcr0);
    assign tx_clr  = w_fcr && ((wdata[0] != fcr0) || (wdata[0] && wdata[2]));
    assign rx_clr  = w_fcr && ((wdata[0] != fcr0) || (wdata[0] && wdata[1]));
    assign rx_pop  = r_rbr;                     // FIFO ignores a pop when empty (I1)
    assign rx_clr_flags = r_lsr;

    // --------------------------------------------------------- interrupts
    reg [4:0] trig;
    always @* begin
        if (!fcr0) trig = 5'd1;
        else case (rxtrig)
            2'd0:    trig = 5'd1;
            2'd1:    trig = 5'd4;
            2'd2:    trig = 5'd8;
            default: trig = 5'd14;
        endcase
    end

    wire rda     = (rx_count >= trig);
    wire rls_act = rls_pend  & ier[2];
    wire rda_act = rda       & ier[0];
    wire thr_act = thre_pend & ier[1];
    assign irq   = rls_act | rda_act | thr_act;

    reg [3:0] iir_id;
    always @* begin
        if      (rls_act) iir_id = 4'b0110;
        else if (rda_act) iir_id = 4'b0100;
        else if (thr_act) iir_id = 4'b0010;
        else              iir_id = 4'b0001;
    end
    wire [7:0] iir = {fcr0, fcr0, 2'b00, iir_id};
    wire thre_reported = (iir_id == 4'b0010);

    // ------------------------------------------------- status registers
    wire [2:0] head_flags = rx_empty ? 3'b000 : rx_head[2:0];   // {pe, fe, bi}
    wire       rxerr      = fcr0 & rx_any_flag;
    wire [7:0] lsr = {rxerr, tx_empty & ~tx_busy, tx_empty,
                      head_flags[0], head_flags[1], head_flags[2], oe, ~rx_empty};

    // effective modem status: loopback maps MCR[3:0] (DCD,RI,DSR,CTS)
    wire [3:0] eff = loop_en ? {mcr[3], mcr[2], mcr[0], mcr[1]} : 4'b0000;
    wire [7:0] msr = {eff, ddcd, teri, ddsr, dcts};

    // ------------------------------------------------------- read mux
    reg [7:0] rd_val;
    always @* begin
        case (addr)
            3'd0:    rd_val = dlab ? dll : (rx_empty ? 8'h00 : rx_head[10:3]);
            3'd1:    rd_val = dlab ? dlm : {4'b0000, ier};
            3'd2:    rd_val = iir;
            3'd3:    rd_val = lcr;
            3'd4:    rd_val = {3'b000, mcr};
            3'd5:    rd_val = lsr;
            3'd6:    rd_val = msr;
            default: rd_val = scr;
        endcase
    end

    // --------------------------------------- receive-line-status events
    wire rx_push_acc    = rx_evt & ~rx_full & ~rx_clr;
    wire evt_oe         = rx_evt &  rx_full & ~rx_clr;
    wire push_flag_head = rx_push_acc & (|rx_evt_flags) &
                          (rx_empty | ((rx_count == 5'd1) & rx_pop));
    wire expose_flag    = rx_pop & (rx_count >= 5'd2) & (|rx_next[2:0]);
    wire rls_set        = evt_oe | push_flag_head | expose_flag;

    // ------------------------------------------------ THRE interrupt events
    wire ier1_rise = w_ier & wdata[1] & ~ier[1];
    wire thre_rise = tx_empty & ~thre_q;
    wire thre_set  = ((thre_rise & ier[1] & ~w_thr) |
                      (ier1_rise & tx_empty) |
                      (fcr_chg & ier[1] & tx_empty)) &
                     ~(w_ier & ~wdata[1]);
    wire thre_clr  = w_thr | (r_iir & thre_reported) | (w_ier & ~wdata[1]);

    // ------------------------------------------------------ sequential
    always @(posedge clk) begin
        if (rst) begin
            dll       <= DIV_RESET[7:0];
            dlm       <= DIV_RESET[15:8];
            ier       <= 4'h0;
            fcr0      <= 1'b0;
            rxtrig    <= 2'b00;
            lcr       <= 8'h00;
            mcr       <= 5'h00;
            scr       <= 8'h00;
            oe        <= 1'b0;
            rls_pend  <= 1'b0;
            thre_pend <= 1'b0;
            thre_q    <= 1'b1;
            eff_q     <= 4'h0;
            dcts      <= 1'b0;
            ddsr      <= 1'b0;
            teri      <= 1'b0;
            ddcd      <= 1'b0;
            rdata     <= 8'h00;
        end else begin
            // ---- register writes
            if (w_dll) dll <= wdata;
            if (w_dlm) dlm <= wdata;
            if (w_ier) ier <= wdata[3:0];
            if (w_fcr) begin
                fcr0 <= wdata[0];
                if (wdata[0]) rxtrig <= wdata[7:6];   // bits 7:1 only if bit 0 = 1
            end
            if (w_lcr) lcr <= wdata;
            if (w_mcr) mcr <= wdata[4:0];
            if (w_scr) scr <= wdata;

            // ---- read data (value before this edge) and flag side effects
            if (rd_en) rdata <= rd_val;

            // overrun: set by event, cleared by LSR read (event wins)
            oe       <= (oe       & ~r_lsr) | evt_oe;
            rls_pend <= (rls_pend & ~r_lsr) | rls_set;
            thre_pend <= (thre_pend & ~thre_clr) | thre_set;
            thre_q   <= tx_empty;

            // ---- MSR delta bits (spec I7: event wins over MSR read)
            eff_q <= eff;
            dcts  <= (dcts & ~r_msr) | (eff[0] ^ eff_q[0]);
            ddsr  <= (ddsr & ~r_msr) | (eff[1] ^ eff_q[1]);
            teri  <= (teri & ~r_msr) | (eff_q[2] & ~eff[2]);
            ddcd  <= (ddcd & ~r_msr) | (eff[3] ^ eff_q[3]);
        end
    end
endmodule
