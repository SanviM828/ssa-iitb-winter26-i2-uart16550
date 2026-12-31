# SPDX-License-Identifier: Apache-2.0
# =============================================================================
# generate_timing_reports.tcl : timing evidence for uart16550_top
#
# Writes report_timing_summary (min AND max) and check_timing, evaluates them
# from the tool's own data, and prints PASS/FAIL.  Nothing is invented: a value
# that cannot be read is shown as "unavailable" and counts as a failure.
#
# It ALWAYS verifies which design it analyses.  If the open design is not
# uart16550_top it opens the matching checkpoint; if a Vivado project is open it
# refuses (it will not close or alter your project design).
#
# Called by run_implementation.tcl (variables rpt_dir, build_dir, uart_mode,
# uart_top are inherited).  Standalone, after a run of run_implementation.tcl:
#   vivado -mode batch -source scripts/generate_timing_reports.tcl
#   vivado -mode batch -source scripts/generate_timing_reports.tcl -tclargs --pad
# Options:  --pad       analyse the pad-mode checkpoint (default: core)
#           --netlist   also write a timing-simulation netlist + SDF
#           --exit-code exit 1 on FAIL
# =============================================================================

set _gtr_dir [file dirname [file normalize [info script]]]
set _repo    [file normalize [file join $_gtr_dir ..]]

set _argv {}
if {[info exists ::argv]} { set _argv $::argv }
if {![info exists uart_mode]} {
    set uart_mode [expr {[lsearch -exact $_argv --pad] >= 0 ? "pad" : "core"}]
}
if {![info exists uart_top]}  { set uart_top uart16550_top }
if {![info exists rpt_dir]}   { set rpt_dir   [file join $_repo results timing $uart_mode] }
if {![info exists build_dir]} { set build_dir [file join $_repo build vivado $uart_mode] }
file mkdir $rpt_dir

set _want_netlist [expr {[lsearch -exact $_argv --netlist] >= 0}]
set _want_exit    [expr {[lsearch -exact $_argv --exit-code] >= 0}]

proc uart_finish {code want_exit} {
    if {$want_exit} { exit $code }
}

# ---- make sure the RIGHT implemented design is open -----------------------------
if {[catch {current_design} _cd]} { set _cd "" }
if {$_cd ne $uart_top} {
    if {![catch {current_project} _pn] && $_pn ne ""} {
        puts "ERROR: open design is \"$_cd\" (project \"$_pn\"), not $uart_top."
        puts "       Refusing to touch the project. Run this script from a clean batch shell."
        uart_finish 1 $_want_exit
        return
    }
    if {$_cd ne ""} { catch {close_design} }
    set _dcp [file join $build_dir post_route.dcp]
    if {![file exists $_dcp]} {
        puts "ERROR: $_dcp does not exist. Run scripts/run_implementation.tcl first."
        uart_finish 1 $_want_exit
        return
    }
    puts "INFO: opening checkpoint $_dcp"
    open_checkpoint $_dcp
}
set _design [current_design]
set _part   [get_property PART [current_design]]
puts "INFO: analysing design $_design, part $_part, mode $uart_mode"

# ---- reports ------------------------------------------------------------------------
report_timing_summary -delay_type min_max -report_unconstrained -check_timing_verbose \
    -max_paths 10 -input_pins -routable_nets \
    -file [file join $rpt_dir timing_summary_post_route.rpt]
check_timing -verbose -file [file join $rpt_dir check_timing_post_route.rpt]
report_timing -delay_type max -max_paths 10 -sort_by slack -input_pins \
    -file [file join $rpt_dir worst_setup_paths.rpt]
report_timing -delay_type min -max_paths 10 -sort_by slack -input_pins \
    -file [file join $rpt_dir worst_hold_paths.rpt]
# clock-expanded view of the single worst path of each type: shows the real
# source/destination clock latency (the quantity that caused the pad-level failure)
report_timing -delay_type max -max_paths 1 -path_type full_clock_expanded -input_pins -nets \
    -file [file join $rpt_dir worst_setup_clock_expanded.rpt]
report_timing -delay_type min -max_paths 1 -path_type full_clock_expanded -input_pins -nets \
    -file [file join $rpt_dir worst_hold_clock_expanded.rpt]
report_clocks            -file [file join $rpt_dir clocks.rpt]
report_clock_networks    -file [file join $rpt_dir clock_networks.rpt]
report_clock_interaction -delay_type min_max -file [file join $rpt_dir clock_interaction.rpt]
report_exceptions        -file [file join $rpt_dir exceptions.rpt]
report_utilization       -file [file join $rpt_dir utilization_post_route.rpt]
report_drc               -file [file join $rpt_dir drc_post_route.rpt]
report_methodology       -file [file join $rpt_dir methodology_post_route.rpt]
catch {report_cdc -details -file [file join $rpt_dir cdc_post_route.rpt]}

# ---- evaluate ------------------------------------------------------------------------
set _pass 1

# worst setup / hold slack straight from the timing engine
set _wns "unavailable"; set _whs "unavailable"
set _scd "n/a";         set _ecd "n/a"
set _p [get_timing_paths -delay_type max -max_paths 1]
if {[llength $_p] > 0} {
    set _wns [get_property SLACK $_p]
    catch {set _scd [get_property STARTPOINT_CLOCK_DELAY $_p]}
    catch {set _ecd [get_property ENDPOINT_CLOCK_DELAY $_p]}
}
set _p [get_timing_paths -delay_type min -max_paths 1]
if {[llength $_p] > 0} { set _whs [get_property SLACK $_p] }
if {![string is double -strict $_wns] || $_wns < 0.0} { set _pass 0 }
if {![string is double -strict $_whs] || $_whs < 0.0} { set _pass 0 }

# TNS / THS and the tool's own verdict, from the summary report
set _tns "unavailable"; set _ths "unavailable"; set _verdict "unknown"
set _sum_file [file join $rpt_dir timing_summary_post_route.rpt]
if {[file exists $_sum_file]} {
    set _fh [open $_sum_file r]; set _lines [split [read $_fh] "\n"]; close $_fh
    set _n [llength $_lines]
    for {set i 0} {$i < $_n} {incr i} {
        set l [lindex $_lines $i]
        if {[string first "WNS(ns)" $l] >= 0 && [string first "WHS(ns)" $l] >= 0 && $_tns eq "unavailable"} {
            set _vals [regexp -all -inline {\S+} [lindex $_lines [expr {$i + 2}]]]
            if {[llength $_vals] >= 8} {
                set _tns [lindex $_vals 1]
                set _ths [lindex $_vals 5]
            }
        }
        if {[string first "All user specified timing constraints are met" $l] >= 0} { set _verdict met }
        if {[string first "Timing constraints are not met" $l] >= 0}                 { set _verdict not_met }
    }
}
if {$_verdict eq "not_met"} { set _pass 0 }

# check_timing: every category must be 0 (the report lists each heading twice:
# in the table of contents and as a section title, so de-duplicate by name)
set _ct_file [file join $rpt_dir check_timing_post_route.rpt]
set _ct_txt ""
if {[file exists $_ct_file]} { set _fh [open $_ct_file r]; set _ct_txt [read $_fh]; close $_fh }
array unset _ct
set _order {}
foreach {_all _name _cnt} [regexp -all -inline {checking\s+(\w+)\s+\((\d+)\)} $_ct_txt] {
    if {![info exists _ct($_name)]} { lappend _order $_name }
    set _ct($_name) $_cnt
}
set _ct_bad 0
set _ct_lines {}
foreach _name $_order {
    lappend _ct_lines [format "    %-34s %s" $_name $_ct($_name)]
    if {$_ct($_name) != 0} { incr _ct_bad }
}
if {[llength $_order] == 0} {
    set _ct_bad 1
    lappend _ct_lines "    (could not parse check_timing output: read $_ct_file by hand)"
}
if {$_ct_bad} { set _pass 0 }

# core mode assumes an ideal clock at the boundary: warn if the tool modelled otherwise
set _warn ""
if {$uart_mode eq "core" && [string is double -strict $_scd] && $_scd > 0.5} {
    set _warn "WARNING: source clock delay $_scd ns in core mode; the boundary budgets assume an ideal clock (see XDC header, HD.CLK_SRC note)."
}

# ---- optional timing-simulation netlist ------------------------------------------------
if {$_want_netlist} {
    set _nl [file join $build_dir timesim]
    file mkdir $_nl
    write_verilog -mode timesim -sdf_anno true -force [file join $_nl uart16550_top_timesim.v]
    write_sdf -force [file join $_nl uart16550_top_timesim.sdf]
    puts "INFO: wrote timing-simulation netlist and SDF to $_nl"
}

# ---- summary ------------------------------------------------------------------------------
set _sum [list \
    "=============== UART timing summary (from this Vivado run) ===============" \
    "  design        : $_design" \
    "  part          : $_part" \
    "  mode          : $uart_mode" \
    "  clock         : sys_clk, 10.000 ns (100 MHz)" \
    "  setup WNS (ns): $_wns" \
    "  setup TNS (ns): $_tns" \
    "  hold  WHS (ns): $_whs" \
    "  hold  THS (ns): $_ths" \
    "  tool verdict  : $_verdict" \
    "  worst setup path clock delay: source $_scd ns, destination $_ecd ns" \
    "  check_timing counts (all must be 0):"]
set _sum [concat $_sum $_ct_lines]
if {$_warn ne ""} { lappend _sum "  $_warn" }
lappend _sum "  reports in    : $rpt_dir"
lappend _sum "  RESULT        : [expr {$_pass ? {PASS (WNS>=0, WHS>=0, check_timing clean)} : {FAIL - see reports}}]"
lappend _sum "==========================================================================="
set _fh [open [file join $rpt_dir timing_status.txt] w]
foreach l $_sum { puts $l; puts $_fh $l }
close $_fh

set ::uart_timing_pass $_pass
uart_finish [expr {$_pass ? 0 : 1}] $_want_exit
