#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""16550 baud-rate table generator for the I-2 UART specification.

Formula (PC16550D datasheet, Section 8.5.1):

    divisor = f_ref / (16 x baud)          baud = f_ref / (16 x divisor)
    divisor = {DLM[7:0], DLL[7:0]}         (16 bits)

All arithmetic is exact (fractions.Fraction); the divisor is rounded to the
nearest integer, halves up. Nothing here depends on the FPGA board.

Usage:
    python scripts/baud_table.py                      # Markdown tables, 100 MHz
    python scripts/baud_table.py --clk 50000000       # another reference clock
    python scripts/baud_table.py --csv                # main table as CSV
    python scripts/baud_table.py --check  spec/uart16550_week1_spec.md
    python scripts/baud_table.py --update spec/uart16550_week1_spec.md
    python scripts/baud_table.py --selftest
"""
import argparse
import math
import re
import sys
from fractions import Fraction

CLK_HZ_DEFAULT = 100_000_000

# (baud, status). 115200 and 230400 are required by the project description,
# 921600 is its stretch goal; the others are informational.
RATES = [
    (9600, "informational"),
    (19200, "informational"),
    (38400, "informational"),
    (57600, "informational"),
    (115200, "required"),
    (230400, "required"),
    (460800, "informational"),
    (921600, "stretch"),
]

# Stop-bit sampling point measured from the start edge, in bit times:
# 8N1 = start + 8 data + half a stop bit = 9.5; with parity (8E1/8O1) = 10.5.
STOP_SAMPLE_BITS_PARITY = Fraction(21, 2)

MARK_TABLE = ("<!-- BAUD_TABLE_BEGIN -->", "<!-- BAUD_TABLE_END -->")
MARK_TIMING = ("<!-- BAUD_TIMING_BEGIN -->", "<!-- BAUD_TIMING_END -->")


def round_half_up(x):
    return math.floor(x + Fraction(1, 2))


def compute(baud, clk):
    exact = Fraction(clk, 16 * baud)
    div = round_half_up(exact)
    if not 1 <= div <= 0xFFFF:
        raise ValueError("divisor %d for %d baud at %d Hz is outside 1..65535"
                         % (div, baud, clk))
    actual = Fraction(clk, 16 * div)
    err = (actual - baud) / baud * 100
    clocks_per_bit = 16 * div
    return dict(baud=baud, exact=exact, div=div, dlm=div >> 8, dll=div & 0xFF,
                actual=actual, err=err, cpb=clocks_per_bit,
                drift=abs(err) * STOP_SAMPLE_BITS_PARITY)


def main_table(clk):
    hdr = ("| Baud | Status | Exact divisor | Divisor | DLM | DLL | Actual baud | "
           "Error | Clocks per bit | Stop-bit sample drift (% of a bit) |")
    sep = "|---|---|---|---|---|---|---|---|---|---|"
    rows = [MARK_TABLE[0], hdr, sep]
    for baud, status in RATES:
        r = compute(baud, clk)
        cells = [str(baud), status, "%.4f" % float(r["exact"]), str(r["div"]),
                 "0x%02X" % r["dlm"], "0x%02X" % r["dll"],
                 "%.1f" % float(r["actual"]), "%+.3f%%" % float(r["err"]),
                 str(r["cpb"]), "%.1f" % float(r["drift"])]
        if status == "required":
            cells = ["**%s**" % c for c in cells]
        elif status == "stretch":
            cells[1] = "**stretch**"
        rows.append("| " + " | ".join(cells) + " |")
    rows.append(MARK_TABLE[1])
    return "\n".join(rows)


def timing_table(clk):
    hdr = ("| Baud | Ideal bit time (us) | Actual bit time (us) | "
           "16x tick period (clocks) | 8N1 character (clocks / us) | "
           "8E1 or 8O1 character (clocks / us) | Max characters per second (8N1) |")
    sep = "|---|---|---|---|---|---|---|"
    rows = [MARK_TIMING[0], hdr, sep]
    us = Fraction(1_000_000, clk)                 # microseconds per clock
    for baud, status in RATES:
        r = compute(baud, clk)
        c8n1 = 10 * r["cpb"]
        c8e1 = 11 * r["cpb"]
        cells = [str(baud), "%.3f" % (1e6 / baud), "%.3f" % float(r["cpb"] * us),
                 str(r["div"]), "%d / %.2f" % (c8n1, float(c8n1 * us)),
                 "%d / %.2f" % (c8e1, float(c8e1 * us)),
                 str(round_half_up(r["actual"] / 10))]
        if status == "required":
            cells = ["**%s**" % c for c in cells]
        rows.append("| " + " | ".join(cells) + " |")
    rows.append(MARK_TIMING[1])
    return "\n".join(rows)


def csv_table(clk):
    out = ["baud,status,exact_divisor,divisor,dlm,dll,actual_baud,error_percent,"
           "clocks_per_bit,stop_bit_drift_percent"]
    for baud, status in RATES:
        r = compute(baud, clk)
        out.append("%d,%s,%.4f,%d,0x%02X,0x%02X,%.1f,%+.3f,%d,%.1f" % (
            baud, status, float(r["exact"]), r["div"], r["dlm"], r["dll"],
            float(r["actual"]), float(r["err"]), r["cpb"], float(r["drift"])))
    return "\n".join(out)


def block(text, marks):
    m = re.search(re.escape(marks[0]) + r".*?" + re.escape(marks[1]), text, re.S)
    return m


def check(path, clk):
    text = open(path, encoding="utf-8").read()
    ok = True
    for name, marks, gen in (("baud table", MARK_TABLE, main_table),
                             ("timing table", MARK_TIMING, timing_table)):
        m = block(text, marks)
        if not m:
            print("MISSING markers for %s in %s" % (name, path))
            ok = False
        elif m.group(0).strip() != gen(clk).strip():
            print("MISMATCH: %s in %s differs from the script output" % (name, path))
            ok = False
        else:
            print("OK: %s matches the script output" % name)
    return 0 if ok else 1


def update(path, clk):
    text = open(path, encoding="utf-8").read()
    for marks, gen in ((MARK_TABLE, main_table), (MARK_TIMING, timing_table)):
        m = block(text, marks)
        if not m:
            print("markers %s not found in %s" % (marks[0], path))
            return 1
        text = text[:m.start()] + gen(clk) + text[m.end():]
    open(path, "w", encoding="utf-8").write(text)
    print("updated tables in", path)
    return 0


def selftest():
    # 1. Values printed in the I-2 project description (100 MHz reference).
    published = {115200: (54, 115741, 0.47),
                 230400: (27, 231481, 0.47),
                 921600: (7, 892857, -3.12)}
    for baud, (div, actual, err) in published.items():
        r = compute(baud, CLK_HZ_DEFAULT)
        assert r["div"] == div, (baud, r["div"], div)
        assert round(float(r["actual"])) == actual, (baud, float(r["actual"]))
        assert round(float(r["err"]), 2) == err, (baud, float(r["err"]))
    # 2. Independent recomputation with plain floats for every row.
    for baud, _ in RATES:
        r = compute(baud, CLK_HZ_DEFAULT)
        div_f = math.floor(CLK_HZ_DEFAULT / (16 * baud) + 0.5)
        act_f = CLK_HZ_DEFAULT / (16 * div_f)
        err_f = (act_f - baud) / baud * 100
        assert r["div"] == div_f
        assert abs(float(r["actual"]) - act_f) < 1e-6
        assert abs(float(r["err"]) - err_f) < 1e-9
        assert (r["dlm"] << 8 | r["dll"]) == r["div"]
        assert r["cpb"] == 16 * r["div"]
    # 3. Spec-level invariants.
    assert compute(115200, CLK_HZ_DEFAULT)["dll"] == 0x36      # reset divisor
    assert compute(230400, CLK_HZ_DEFAULT)["dll"] == 0x1B
    assert compute(921600, CLK_HZ_DEFAULT)["dll"] == 0x07
    print("selftest passed: project-description values and float recomputation agree")
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--clk", type=int, default=CLK_HZ_DEFAULT,
                    help="reference clock in Hz (default 100000000)")
    ap.add_argument("--csv", action="store_true", help="print the main table as CSV")
    ap.add_argument("--check", metavar="MD", help="verify tables in a Markdown file")
    ap.add_argument("--update", metavar="MD", help="rewrite the tables in a Markdown file")
    ap.add_argument("--selftest", action="store_true", help="run built-in assertions")
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    if a.check:
        return check(a.check, a.clk)
    if a.update:
        return update(a.update, a.clk)
    if a.csv:
        print(csv_table(a.clk))
        return 0
    print(main_table(a.clk))
    print()
    print(timing_table(a.clk))
    return 0


if __name__ == "__main__":
    sys.exit(main())
