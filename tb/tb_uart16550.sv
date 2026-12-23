// SPDX-License-Identifier: Apache-2.0
// Integration testbench for uart16550_top.
// Covers T06 (RX into FIFO), T09 (100 continuous bytes with concurrent draining),
// and T10 (RX FIFO overrun while preserving the first 16 bytes).
`timescale 1ns/1ps

module tb_uart16550;
    localparam integer DIV = 2;
    localparam integer BIT_CYCLES = 16 * DIV;

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg  [2:0]  addr = 3'd0;
    reg  [7:0]  wdata = 8'd0;
    reg         wr = 1'b0;
    reg         rd = 1'b0;
    reg         rxd = 1'b1;
    wire [7:0]  rdata;
    wire        irq;
    wire        txd;

    integer i;
    integer sent_idx;
    integer recv_idx;
    reg [7:0] value;
    reg [7:0] lsr_value;

    function [7:0] stream_byte;
        input integer index;
        begin
            stream_byte = (index * 8'h3D) ^ 8'hA7;
        end
    endfunction

    uart16550_top #(
        .CLK_HZ(100000000),
        .DIV_RESET(DIV)
    ) dut (
        .clk(clk), .rst(rst),
        .addr(addr), .wdata(wdata), .rdata(rdata),
        .wr(wr), .rd(rd), .irq(irq),
        .rxd(rxd), .txd(txd)
    );

    always #5 clk = ~clk;

    task check;
        input condition;
        input [8*120-1:0] message;
        begin
            if (condition !== 1'b1) begin
                $display("TB_RESULT: FAIL tb_uart16550: %0s", message);
                $fatal(1, "integration check failed");
            end
        end
    endtask

    task cycle;
        begin
            @(posedge clk);
            #1;
        end
    endtask

    task bus_write;
        input [2:0] a;
        input [7:0] d;
        begin
            @(negedge clk);
            addr  = a;
            wdata = d;
            wr    = 1'b1;
            rd    = 1'b0;
            @(posedge clk);
            @(negedge clk);
            wr    = 1'b0;
            addr  = 3'd0;
            wdata = 8'd0;
        end
    endtask

    task bus_read;
        input [2:0] a;
        output [7:0] d;
        begin
            @(negedge clk);
            addr = a;
            rd   = 1'b1;
            wr   = 1'b0;
            @(posedge clk);
            #1;
            d = rdata;
            @(negedge clk);
            rd   = 1'b0;
            addr = 3'd0;
        end
    endtask

    // Drive one 8N1 frame. Each serial bit spans exactly 16*DIV system clocks.
    // Transitions occur on falling clock edges to avoid testbench/DUT races.
    task send_byte;
        input [7:0] d;
        integer b;
        begin
            @(negedge clk);
            rxd = 1'b0;                         // start
            repeat (BIT_CYCLES) @(negedge clk);
            for (b = 0; b < 8; b = b + 1) begin
                rxd = d[b];
                repeat (BIT_CYCLES) @(negedge clk);
            end
            rxd = 1'b1;                         // stop
            repeat (BIT_CYCLES) @(negedge clk);
        end
    endtask

    // Poll LSR until DR is asserted, then return the RBR byte.
    task wait_and_read_byte;
        output [7:0] d;
        integer timeout;
        reg [7:0] status;
        begin
            timeout = 0;
            status = 8'h00;
            while (!status[0] && timeout < 5000) begin
                bus_read(3'd5, status);
                timeout = timeout + 1;
            end
            check(status[0], "timed out waiting for LSR.DR");
            bus_read(3'd0, d);
        end
    endtask

    initial begin : watchdog
        #100_000_000;
        $display("TB_RESULT: FAIL tb_uart16550 (watchdog timeout)");
        $fatal(1, "watchdog timeout");
    end

    initial begin
        // Reset and configure 8N1, FIFO enabled, RX/TX FIFO reset.
        repeat (5) cycle;
        @(negedge clk);
        rst = 1'b0;
        bus_write(3'd3, 8'h03);                 // 8N1, DLAB=0
        bus_write(3'd2, 8'h07);                 // FIFO enable + RX/TX reset
        bus_write(3'd1, 8'h00);                 // interrupts disabled for these tests

        // T06: a received byte must appear in RBR and set LSR.DR.
        send_byte(8'hA6);
        repeat (4) cycle;
        bus_read(3'd5, lsr_value);
        check(lsr_value[0], "T06: LSR.DR was not set after a valid frame");
        bus_read(3'd0, value);
        check(value === 8'hA6, "T06: RBR returned incorrect data");
        bus_read(3'd5, lsr_value);
        check(!lsr_value[0], "T06: LSR.DR did not clear after draining RX FIFO");

        // T09: transmit 100 frames without inter-frame gaps while a concurrent
        // bus-side consumer drains RBR. This exercises continuous reception
        // without overflowing the 16-entry FIFO.
        sent_idx = 0;
        recv_idx = 0;
        fork
            begin : sender_t09
                for (sent_idx = 0; sent_idx < 100; sent_idx = sent_idx + 1)
                    send_byte(stream_byte(sent_idx));
            end
            begin : receiver_t09
                reg [7:0] got;
                for (recv_idx = 0; recv_idx < 100; recv_idx = recv_idx + 1) begin
                    wait_and_read_byte(got);
                    check(got === stream_byte(recv_idx),
                          "T09: byte mismatch in 100-byte back-to-back stream");
                end
            end
        join
        repeat (4) cycle;
        bus_read(3'd5, lsr_value);
        check(!lsr_value[0], "T09: unexpected extra byte after 100-byte stream");

        // T10: leave the RX FIFO undrained, send 17 bytes, and verify that
        // OE is set while the original 16 entries remain intact.
        for (i = 0; i < 17; i = i + 1)
            send_byte(8'h20 + i);
        repeat (4) cycle;

        bus_read(3'd5, lsr_value);
        check(lsr_value[0], "T10: DR must be set when FIFO contains data");
        check(lsr_value[1], "T10: OE must be set after the 17th character");

        // Reading LSR clears OE. The 17th byte must not have replaced any
        // of the first 16 FIFO entries.
        bus_read(3'd5, lsr_value);
        check(!lsr_value[1], "T10: OE did not clear after LSR read");

        for (i = 0; i < 16; i = i + 1) begin
            bus_read(3'd0, value);
            check(value === (8'h20 + i),
                  "T10: one of the original 16 FIFO bytes was corrupted");
        end
        bus_read(3'd5, lsr_value);
        check(!lsr_value[0], "T10: FIFO should be empty after reading 16 bytes");

        $display("TB_RESULT: PASS tb_uart16550 (T06, T09, T10)");
        $finish;
    end
endmodule
