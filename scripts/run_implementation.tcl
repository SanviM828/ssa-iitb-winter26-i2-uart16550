# SPDX-License-Identifier: Apache-2.0
# =============================================================================
# run_implementation.tcl : synthesis + implementation of uart16550_top
#
# Non-project (in-memory) flow.  Run it in a FRESH batch process:
#   vivado -mode batch -source scripts/run_implementation.tcl
#   vivado -mode batch -source scripts/run_implementation.tcl -tclargs --exit-code
#   vivado -mode batch -source scripts/run_implementation.tcl -tclargs --pad
#
# Modes
#   core (default)  Out-of-context synthesis: the core is timed at its own
#                   boundary against the budgets in constraints/uart16550_timing.xdc.
#                   No IBUF/OBUF/BUFG are inserted.  This is the meaningful timing
#                   check for a board-independent IP core.
#   --pad           Diagnostic only: the core is treated as a chip top (IBUF/OBUF/
#                   BUFG, auto-placed pins).  With the provisional 2.5 ns output
#                   budget this is EXPECTED TO FAIL on every output, because the
#                   clock reaches the flops ~5 ns after the pin (see the XDC
#                   header).  It exists to reproduce and document that effect and
#                   as the starting point for a future board wrapper.
#   --exit-code     exit with status 0 (pass) / 1 (fail), for scripting.
#
# Part: xc7z020clg400-1 (provisional; no board assumed).
# Inputs : rtl/*.v   constraints/uart16550_timing.xdc
# Outputs: build/vivado/<mode>/*.dcp      checkpoints (not for git)
#          results/timing/<mode>/*.rpt    reports (see generate_timing_reports.tcl)
# No bitstream is produced (no board, no pin constraints).
# This script has not been run by its author; every number it prints comes from
# your Vivado run.
# =============================================================================

set _dir   [file dirname [file normalize [info script]]]
set _repo  [file normalize [file join $_dir ..]]

set _argv {}
if {[info exists ::argv]} { set _argv $::argv }
set _want_exit [expr {[lsearch -exact $_argv --exit-code] >= 0}]
set uart_mode  [expr {[lsearch -exact $_argv --pad] >= 0 ? "pad" : "core"}]

set part      xc7z020clg400-1
set top       uart16550_top
set uart_top  $top
set rtl_dir   [file join $_repo rtl]
set xdc_file  [file join $_repo constraints uart16550_timing.xdc]
set build_dir [file join $_repo build vivado $uart_mode]
set rpt_dir   [file join $_repo results timing $uart_mode]

proc uart_fail {msg want_exit} {
    puts "ERROR: $msg"
    puts "IMPLEMENTATION RESULT: FAIL"
    if {$want_exit} { exit 1 }
    return -code error $msg
}

# ---- refuse to run inside an open Vivado project -------------------------------
# Mixing this in-memory flow with an open project (for example the T-1 block
# design "design_1") makes later commands act on the wrong design and produces
# stale-design errors such as the refresh_design message.
if {![catch {current_project} _pn] && $_pn ne ""} {
    uart_fail "a Vivado project (\"$_pn\") is open. Run this script from a clean shell: vivado -mode batch -source scripts/run_implementation.tcl (or close_project first)." $_want_exit
}
catch {close_design}

# ---- inputs ------------------------------------------------------------------------
set rtl_files [lsort [glob -nocomplain -directory $rtl_dir *.v]]
if {[llength $rtl_files] == 0} { uart_fail "no RTL found in $rtl_dir" $_want_exit }
if {![file exists $xdc_file]}  { uart_fail "missing constraints file $xdc_file" $_want_exit }
file mkdir $build_dir
file mkdir $rpt_dir

set _names {}
foreach f $rtl_files { lappend _names [file tail $f] }
puts "INFO: mode=$uart_mode part=$part top=$top"
puts "INFO: RTL files: $_names"
puts "INFO: constraints: $xdc_file"

# ---- synthesis ---------------------------------------------------------------------
if {[catch {
    foreach f $rtl_files { read_verilog $f }
    read_xdc $xdc_file
    set _sargs [list -top $top -part $part]
    if {$uart_mode eq "core"} { lappend _sargs -mode out_of_context }
    synth_design {*}$_sargs
    write_checkpoint -force [file join $build_dir post_synth.dcp]
    report_utilization -file [file join $rpt_dir synth_utilization.rpt]
    report_clocks      -file [file join $rpt_dir synth_clocks.rpt]
    check_timing -verbose -file [file join $rpt_dir synth_check_timing.rpt]
} err]} { uart_fail "synthesis failed: $err" $_want_exit }

# ---- implementation (opt -> place -> phys_opt -> route -> post-route phys_opt) ----
if {[catch {
    opt_design
    place_design
    phys_opt_design
    route_design
    # one more pass only if a setup violation remains after routing
    set _p [get_timing_paths -delay_type max -max_paths 1]
    if {[llength $_p] > 0 && [get_property SLACK $_p] < 0.0} {
        puts "INFO: setup slack [get_property SLACK $_p] ns after route_design, running post-route phys_opt_design"
        phys_opt_design
    }
    write_checkpoint -force [file join $build_dir post_route.dcp]
} err]} { uart_fail "implementation failed: $err" $_want_exit }

# ---- timing evidence (reads the design just routed, verifies its name) -----------
if {[catch { source [file join $_dir generate_timing_reports.tcl] } err]} {
    uart_fail "timing report generation failed: $err" $_want_exit
}

if {[info exists ::uart_timing_pass] && $::uart_timing_pass} {
    puts "IMPLEMENTATION RESULT: PASS ($uart_mode mode: WNS >= 0, WHS >= 0, check_timing clean; see results/timing/$uart_mode/)"
    if {$_want_exit} { exit 0 }
} else {
    puts "IMPLEMENTATION RESULT: FAIL ($uart_mode mode; see results/timing/$uart_mode/timing_status.txt)"
    if {$_want_exit} { exit 1 }
}
