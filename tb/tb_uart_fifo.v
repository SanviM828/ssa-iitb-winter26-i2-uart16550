// SPDX-License-Identifier: Apache-2.0
// Self-checking testbench for uart_fifo (supports T09 / T10 FIFO behaviour).
// Each fifo_checker holds a DUT plus a cycle-accurate reference model and
// compares every output at every falling clock edge.
`timescale 1ns/1ps

module fifo_checker #(
    parameter WIDTH  = 11,
    parameter FLAG_W = 3
) (
    input  wire             clk,
    input  wire             rst,
    input  wire             clr,
    input  wire             push,
    input  wire [10:0]      din_full,
    input  wire             pop,
    input  wire             clr_flags
);
    wire [WIDTH-1:0] din = din_full[WIDTH-1:0];
    wire [WIDTH-1:0] dout, dout_next;
    wire             full, empty, any_flag;
    wire [4:0]       count;

    uart_fifo #(.WIDTH(WIDTH), .FLAG_W(FLAG_W)) dut (
        .clk(clk), .rst(rst), .clr(clr), .push(push), .din(din), .pop(pop),
        .clr_flags(clr_flags), .dout(dout), .dout_next(dout_next),
        .full(full), .empty(empty), .count(count), .any_flag(any_flag)
    );

    // ---------------- reference model (queue, index 0 = head)
    localparam [WIDTH-1:0] FM = (FLAG_W == 0) ? {WIDTH{1'b0}} : ({WIDTH{1'b1}} >> (WIDTH - FLAG_W));
    reg [WIDTH-1:0] q [0:15];
    integer qn, i;
    reg dp, dq;
    reg m_any;

    initial qn = 0;
    always @(posedge clk) begin
        if (rst || clr) begin
            qn = 0;
        end else begin
            dp = push && (qn < 16);
            dq = pop  && (qn > 0);
            if (!dq && clr_flags && qn > 0) q[0] = q[0] & ~FM;
            if (dq) begin
                for (i = 0; i < 15; i = i + 1) q[i] = q[i+1];
                qn = qn - 1;
            end
            if (dp) begin
                q[qn] = din;
                qn = qn + 1;
            end
        end
    end

    // ---------------- compare
    always @(negedge clk) if (!rst) begin
        m_any = 1'b0;
        for (i = 0; i < 16; i = i + 1)
            if (i < qn && ((q[i] & FM) != 0)) m_any = 1'b1;
        if (count !== qn[4:0] || full !== (qn == 16) || empty !== (qn == 0)) begin
            $display("TB_RESULT: FAIL tb_uart_fifo (W=%0d) count/full/empty: dut %0d/%b/%b model %0d", WIDTH, count, full, empty, qn);
            $fatal(1, "fifo status mismatch");
        end
        if (qn > 0 && dout !== q[0]) begin
            $display("TB_RESULT: FAIL tb_uart_fifo (W=%0d) head: dut %h model %h", WIDTH, dout, q[0]);
            $fatal(1, "fifo head mismatch");
        end
        if (qn > 1 && dout_next !== q[1]) begin
            $display("TB_RESULT: FAIL tb_uart_fifo (W=%0d) next: dut %h model %h", WIDTH, dout_next, q[1]);
            $fatal(1, "fifo next mismatch");
        end
        if (any_flag !== m_any) begin
            $display("TB_RESULT: FAIL tb_uart_fifo (W=%0d) any_flag: dut %b model %b", WIDTH, any_flag, m_any);
            $fatal(1, "fifo any_flag mismatch");
        end
    end
endmodule

module tb_uart_fifo;
    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg         clr = 1'b0, push = 1'b0, pop = 1'b0, clr_flags = 1'b0;
    reg  [10:0] din = 11'd0;
    integer     seed = 32'h1655_0001;
    integer     n, r;

    always #5 clk = ~clk;

    // 11-bit RX style FIFO (3 flag bits) and 8-bit TX style FIFO (no flags)
    fifo_checker #(.WIDTH(11), .FLAG_W(3)) chk_rx (.clk(clk), .rst(rst), .clr(clr), .push(push),
        .din_full(din), .pop(pop), .clr_flags(clr_flags));
    fifo_checker #(.WIDTH(8),  .FLAG_W(0)) chk_tx (.clk(clk), .rst(rst), .clr(clr), .push(push),
        .din_full(din), .pop(pop), .clr_flags(1'b0));

    initial begin : watchdog
        #20_000_000;
        $display("TB_RESULT: FAIL tb_uart_fifo (timeout)");
        $fatal(1, "timeout");
    end

    task cycle; begin @(posedge clk); #1; end endtask

    task idle; begin push = 0; pop = 0; clr = 0; clr_flags = 0; end endtask

    task do_push(input [10:0] d); begin idle; push = 1; din = d; cycle; idle; end endtask
    task do_pop;                  begin idle; pop = 1;           cycle; idle; end endtask

    initial begin
        repeat (3) cycle;
        rst = 1'b0;
        cycle;

        // ---- directed: pop on empty is ignored
        do_pop; do_pop;

        // ---- directed: fill to 16, extra pushes rejected, order preserved
        for (n = 0; n < 16; n = n + 1) do_push({8'(n + 8'h10), 3'b000});
        for (n = 0; n < 4;  n = n + 1) do_push(11'h7FF);          // rejected: FIFO full
        // push + pop on a FULL fifo: push rejected, pop performed
        idle; push = 1; pop = 1; din = 11'h555; cycle; idle;
        for (n = 0; n < 15; n = n + 1) do_pop;
        do_pop;                                                   // now empty

        // ---- directed: simultaneous push/pop in the middle, pointer wraparound
        do_push(11'h101); do_push(11'h102);
        for (n = 0; n < 100; n = n + 1) begin
            idle; push = 1; pop = 1; din = {n[7:0], 3'b000} + 11'd7; cycle; idle;
        end
        for (n = 0; n < 4; n = n + 1) do_pop;

        // ---- directed: flag handling (RX style entries)
        do_push(11'b0000_0001_000);                              // clean
        do_push(11'b0000_0010_100);                              // PE
        do_push(11'b0000_0011_010);                              // FE
        idle; clr_flags = 1; cycle; idle;                        // head clean already
        do_pop;                                                  // pop clean
        idle; clr_flags = 1; cycle; idle;                        // clear PE flag of head
        do_pop; do_pop;
        // flush has priority over a simultaneous push
        do_push(11'h0A8); do_push(11'h0B1);
        idle; clr = 1; push = 1; din = 11'h7AA; cycle; idle;

        // ---- random stress with a model compare on every cycle
        for (n = 0; n < 40000; n = n + 1) begin
            r = $random(seed);
            idle;
            // phase the push/pop bias so that the FIFO repeatedly fills and drains
            if ((n / 1000) % 2 == 0) begin
                push = (r[3:0] < 4'd10); pop = (r[7:4] < 4'd5);
            end else begin
                push = (r[3:0] < 4'd5);  pop = (r[7:4] < 4'd10);
            end
            clr       = (r[15:8] == 8'd0);
            clr_flags = (r[19:16] == 4'd0);
            din       = r[30:20];
            cycle;
        end
        idle; cycle; cycle;

        $display("TB_RESULT: PASS tb_uart_fifo");
        $finish;
    end
endmodule
