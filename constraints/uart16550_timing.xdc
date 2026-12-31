# SPDX-License-Identifier: Apache-2.0
# =============================================================================
# uart16550_timing.xdc : timing constraints for uart16550_top
#
# WHAT THIS FILE MODELS
#   uart16550_top is a board-independent IP CORE.  Its register-bus ports
#   (addr, wdata, wr, rd, rdata, irq), rst, rxd and txd are INTERFACES to other
#   logic in the same FPGA (a bus master, a pin wrapper) - they are not pads.
#   The constraints below therefore budget the core BOUNDARY against the 100 MHz
#   clock.  Run them with the out-of-context flow (scripts/run_implementation.tcl,
#   default mode "core"), where Vivado inserts no IBUF/OBUF/BUFG.
#
# WHY NOT PAD-LEVEL ANALYSIS (what went wrong before)
#   When the bare core was implemented as a chip top, every port received an
#   OBUF/IBUF and the clock an IBUF + BUFG.  The clock then reached the output
#   flip-flops ~5.2 ns after the clk pin, while set_output_delay is referenced to
#   the clk pin.  An output path is then bounded below by
#       clock latency 5.2 + clk->Q 0.46 + OBUF 2.6..2.7  =  8.3 ns
#   against a budget of 10 - 0.035 - out_max(2.5) = 7.465 ns, i.e. it fails by
#   about 0.8 ns with ZERO logic and ZERO routing.  No RTL change can fix that;
#   the output delay is being applied to a clocking structure it does not
#   describe.  Pad-level timing is a property of a board wrapper (clock
#   compensation, pin placement, IOSTANDARD, real device Tco/Tsu/Th), which does
#   not exist in this board-less project.
#
# WHAT IS REAL AND WHAT IS ASSUMED
#   * 100 MHz / 10 ns is a project requirement (I-2 description).
#   * Every I/O number below is a PROVISIONAL BOUNDARY BUDGET for neighbouring
#     logic in the same clock domain.  It is not board data.  Meeting it does not
#     validate physical I/O timing.
#   * The clock is assumed IDEAL at the core boundary (equal clock latency on both
#     sides of the boundary), the usual convention for budgeting an IP core.
#   * No false paths, no multicycle paths, no clock groups.  Single clock domain;
#     the baud rate is a clock ENABLE (tick16), not a generated clock.
#
# BUDGET MODEL (T = 10 ns)
#   Input : neighbouring logic needs up to in_max (clk->Q + routing + its own
#           logic) before the core sees the data; in_min is the earliest the data
#           can change after the clock edge.  Core time budget = T - in_max.
#   Output: neighbouring logic needs out_max (routing + its own logic + setup)
#           after the core's output; out_min is the NEGATIVE of its hold need.
# =============================================================================

# ---- editable boundary budgets (ns) -----------------------------------------
set uart_in_max   3.000   ;# neighbour clk->Q + routing + logic, bus inputs/rxd/rst
set uart_in_min   1.000   ;# neighbour minimum clk->Q + routing
set uart_out_max  2.500   ;# neighbour routing + logic + setup, outputs
set uart_out_min -0.500   ;# -(neighbour hold requirement), outputs

# ---- primary clock ----------------------------------------------------------
create_clock -name sys_clk -period 10.000 -waveform {0.000 5.000} [get_ports clk]

# ---- inputs ------------------------------------------------------------------
# All input ports except the clock: addr[2:0], wdata[7:0], wr, rd, rst, rxd.
# rxd is asynchronous to clk and is captured by a two-flop synchroniser in
# uart_rx.  It is deliberately timed like every other input (no set_false_path):
# its path to the first synchroniser flop is short and does not violate, so no
# exception is needed, and check_timing then has nothing to flag.
set uart_inputs [get_ports -filter {DIRECTION == IN && NAME != "clk"} *]
set_input_delay -clock sys_clk -max $uart_in_max $uart_inputs
set_input_delay -clock sys_clk -min $uart_in_min $uart_inputs

# ---- outputs -----------------------------------------------------------------
# rdata[7:0] (registered), irq (combinational from registered state), txd.
set uart_outputs [get_ports -filter {DIRECTION == OUT} *]
set_output_delay -clock sys_clk -max $uart_out_max $uart_outputs
set_output_delay -clock sys_clk -min $uart_out_min $uart_outputs

# ---- optional, NOT enabled -------------------------------------------------
# To let the out-of-context run model a global clock buffer (and therefore a
# non-zero clock insertion delay), UG905 uses HD.CLK_SRC.  If you enable it, the
# "ideal clock" assumption above no longer holds and the budgets must be
# re-derived, because launch (neighbour) and capture (core) latencies are then
# modelled unequally.
#   set_property HD.CLK_SRC BUFGCTRL_X0Y0 [get_ports clk]

# =============================================================================
# HOW TO FIND AND FIX UNCONSTRAINED PATHS
#   1. check_timing -verbose  (scripts/generate_timing_reports.tcl does this):
#        no_clock                         create_clock must be on get_ports clk
#                                         and the top must be uart16550_top.
#        no_input_delay / no_output_delay a port lacks set_input_delay /
#                                         set_output_delay: compare the listed
#                                         ports with this file (a renamed or
#                                         added port is the usual cause).
#        unconstrained_internal_endpoints a flop is not reached by any clock
#                                         (gated/derived clock); this design uses
#                                         clock enables only.
#        multiple_clock / generated_clocks / loops   must be 0.
#   2. report_timing_summary -report_unconstrained lists every unconstrained
#      endpoint.  Fix the cause; do not hide a path with set_false_path unless it
#      is genuinely asynchronous and the reason is written next to the exception.
#   3. If an I/O path fails, re-read the budgets above first, then fix the RTL.
#      Do not relax a budget only to turn a violation green.
# =============================================================================
