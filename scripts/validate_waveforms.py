#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Validate the WaveDrom register-bus diagrams against the written protocol.

This is NOT RTL. It expands every wave string cell by cell and checks:

 (a) protocol rules of the spec (Section 4.3):
     - wr and rd are never high together                       (R7)
     - addr is valid during a strobe, wdata during a write,
       and both are 'x' (don't care) when idle                 (R3, R8)
     - rdata changes only in the cell after a read strobe or reset (R5, R9)
     - state rows change only in the cell after a transaction or reset (R4)
 (b) behaviour: the drawn rdata / irq / state rows must equal what a small
     model of Sections 3.4 to 3.6 predicts from the strobes, addresses and data
     drawn in the same diagram.

Cell n is the cycle En..En+1. Inputs in cell n are sampled at En+1, so the
model output for cell n+1 is computed from the inputs of cell n. Cell 0 is the
initial state. A drawn 'x' (don't care / unknown) is never compared.

Usage:
    python scripts/validate_waveforms.py spec/waveforms
    python scripts/validate_waveforms.py --selftest spec/waveforms
"""
import copy
import glob
import json
import os
import sys

# ----------------------------------------------------------------------------
# Wave expansion
# ----------------------------------------------------------------------------


def norm_label(s):
    s = str(s)
    try:
        if s.lower().startswith("0x"):
            return int(s, 16)
        return int(s)
    except ValueError:
        return s


def expand(wave, data=None):
    """Return one value per cell: 0, 1, None (x), 'p' (clock), int or str label."""
    data = list(data or [])
    out, last, di = [], None, 0
    for ch in wave:
        if ch == ".":
            out.append(last)
            continue
        if ch in "01":
            last = int(ch)
        elif ch == "x":
            last = None
        elif ch == "p" or ch == "P":
            last = "p"
        elif ch == "=":
            last = norm_label(data[di])
            di += 1
        else:
            raise ValueError("unsupported wave char %r" % ch)
        out.append(last)
    if di != len(data):
        raise ValueError("unused data labels in wave %r" % wave)
    return out


def load(path):
    with open(path) as f:
        obj = json.load(f)
    rows = {}
    for r in obj["signal"]:
        if not r:
            continue
        rows[r["name"]] = expand(r["wave"], r.get("data"))
    return rows


# ----------------------------------------------------------------------------
# Behavioural model (bus-visible behaviour only)
# ----------------------------------------------------------------------------
ADDR_RBR, ADDR_IER, ADDR_IIR, ADDR_LSR, ADDR_SCR = 0, 1, 2, 5, 7


class Model:
    def __init__(self, **kw):
        self.scr = 0x00
        self.ier = 0x00
        self.fcr0 = 0
        self.fifo = []          # list of (data, pe, fe, bi)
        self.oe = 0
        self.rls_pend = 0
        self.thre_pend = 0
        self.thre = 1
        self.temt = 1
        self.rdata = None       # unknown until the first read
        self.__dict__.update(kw)

    # derived values -------------------------------------------------------
    def lsr(self):
        dr = 1 if self.fifo else 0
        pe = fe = bi = 0
        if self.fifo:
            _, pe, fe, bi = self.fifo[0]
        rxerr = 1 if (self.fcr0 and any(e[1] or e[2] or e[3] for e in self.fifo)) else 0
        return (dr | self.oe << 1 | pe << 2 | fe << 3 | bi << 4
                | self.thre << 5 | self.temt << 6 | rxerr << 7)

    def iir_code(self):
        if self.rls_pend and self.ier & 4:
            return 0x06
        if self.fifo and self.ier & 1:      # trigger level 1 in these diagrams
            return 0x04
        if self.thre_pend and self.ier & 2:
            return 0x02
        return 0x01

    def iir(self):
        return self.iir_code() | (0xC0 if self.fcr0 else 0)

    def irq(self):
        return 0 if self.iir_code() == 0x01 else 1

    def head(self):
        return self.fifo[0][0] if self.fifo else "empty"

    # reset / one clock edge -------------------------------------------------
    def reset(self):
        self.__init__()
        self.rdata = 0x00

    def read_value(self, addr):
        return {ADDR_RBR: self.fifo[0][0] if self.fifo else 0x00,
                ADDR_IER: self.ier, ADDR_IIR: self.iir(),
                ADDR_LSR: self.lsr(), ADDR_SCR: self.scr}[addr]

    def edge(self, rst, wr, rd, addr, wdata):
        if rst:
            self.reset()
            return
        if wr:                                   # write wins (I9)
            if addr == ADDR_SCR:
                self.scr = wdata
            elif addr == ADDR_IER:
                self.ier = wdata & 0x0F
            else:
                raise ValueError("model: unsupported write address %s" % addr)
            return
        if rd:
            self.rdata = self.read_value(addr)   # value BEFORE side effects
            if addr == ADDR_RBR and self.fifo:
                self.fifo.pop(0)
            elif addr == ADDR_LSR:
                if self.fifo:
                    d, _, _, _ = self.fifo[0]
                    self.fifo[0] = (d, 0, 0, 0)  # head entry flags cleared
                self.oe = 0
                self.rls_pend = 0
            elif addr == ADDR_IIR:
                if self.iir_code() == 0x02:      # THRE is the reported source
                    self.thre_pend = 0


# Initial conditions of each diagram (cell 0). Reset diagram starts undefined.
SCENARIOS = {
    "bus_write":            dict(scr=0x00),
    "bus_read":             dict(scr=0x55),
    "bus_b2b_rbr":          dict(fifo=[(0x41, 0, 0, 0), (0x42, 0, 0, 0)]),
    "bus_write_then_read":  dict(scr=0x00),
    "bus_sideeffect_lsr":   dict(ier=0x04, oe=1, rls_pend=1, fifo=[(0x30, 0, 0, 0)]),
    "bus_sideeffect_iir":   dict(ier=0x02, fcr0=1, thre_pend=1),
    "bus_reset":            dict(),
}

# Row name -> model accessor
STATE_ROWS = {
    "SCR (state)":            lambda m: m.scr,
    "RX head (state)":   lambda m: m.head(),
    "DR (LSR[0])":    lambda m: 1 if m.fifo else 0,
    "OE (LSR[1])":    lambda m: m.oe,
    "RLS_pend":       lambda m: m.rls_pend,
    "THRE_pend":      lambda m: m.thre_pend,
    "LSR (state)":            lambda m: m.lsr(),
}


def validate(stem, rows):
    errs = []
    n = len(rows["clk"])
    for name, vals in rows.items():
        if len(vals) != n:
            errs.append("row %r has %d cells, clk has %d" % (name, len(vals), n))
    if errs:
        return errs
    rst, wr, rd = rows["rst"], rows["wr"], rows["rd"]
    addr, wdata, rdata, irq = (rows["addr[2:0]"], rows["wdata[7:0]"],
                               rows["rdata[7:0]"], rows["irq"])

    # (a) protocol rules ------------------------------------------------------
    for c in range(n):
        if wr[c] == 1 and rd[c] == 1:
            errs.append("cell %d: wr and rd both high (R7)" % c)
        if (wr[c] == 1 or rd[c] == 1) and not isinstance(addr[c], int):
            errs.append("cell %d: strobe without a valid addr (R3)" % c)
        if wr[c] == 1 and not isinstance(wdata[c], int):
            errs.append("cell %d: write without valid wdata (R3)" % c)
        if wr[c] == 0 and rd[c] == 0 and addr[c] is not None:
            errs.append("cell %d: addr driven while idle, must be x (R8)" % c)
        if wr[c] == 0 and wdata[c] is not None:
            errs.append("cell %d: wdata driven without a write strobe (R8)" % c)
        if c >= 1 and rdata[c] != rdata[c - 1]:
            if not (rd[c - 1] == 1 or rst[c - 1] == 1):
                errs.append("cell %d: rdata changed without a read strobe or "
                            "reset in cell %d (R5/R9)" % (c, c - 1))
    for name in STATE_ROWS:
        if name in rows:
            for c in range(1, n):
                if rows[name][c] != rows[name][c - 1] and not (
                        wr[c - 1] == 1 or rd[c - 1] == 1 or rst[c - 1] == 1):
                    errs.append("cell %d: state row %r changed without a "
                                "transaction or reset in cell %d" % (c, name, c - 1))
    if irq is not None:
        for c in range(1, n):
            if irq[c] != irq[c - 1] and not (wr[c - 1] == 1 or rd[c - 1] == 1
                                              or rst[c - 1] == 1):
                errs.append("cell %d: irq changed without a transaction (R11)" % c)

    # (b) behavioural comparison ---------------------------------------------
    m = Model(**copy.deepcopy(SCENARIOS[stem]))
    expected = {}                                 # cell -> dict of expected values

    def snap():
        d = {name: f(m) for name, f in STATE_ROWS.items()}
        d["irq"] = m.irq()
        d["rdata[7:0]"] = m.rdata
        return d

    expected[0] = snap()
    for c in range(n - 1):
        a = addr[c] if isinstance(addr[c], int) else 0
        w = wdata[c] if isinstance(wdata[c], int) else 0
        m.edge(rst[c] == 1, wr[c] == 1, rd[c] == 1, a, w)
        expected[c + 1] = snap()
    for c in range(n):
        for name, exp in expected[c].items():
            if name not in rows:
                continue
            drawn = rows[name][c]
            if drawn is None:                     # drawn as x: not compared
                continue
            if name == "rdata[7:0]" and drawn == "prev":
                continue
            if exp is None:
                errs.append("cell %d: %s is drawn as %r but the model says "
                            "unknown" % (c, name, drawn))
            elif drawn != exp:
                errs.append("cell %d: %s drawn %r, model predicts %r"
                            % (c, name, drawn, exp))
    return errs


def run(directory):
    bad = 0
    files = sorted(glob.glob(os.path.join(directory, "*.json")))
    for p in files:
        stem = os.path.splitext(os.path.basename(p))[0]
        errs = validate(stem, load(p))
        print("%-24s %s" % (stem, "PASS" if not errs else "FAIL"))
        for e in errs:
            print("    " + e)
        bad += bool(errs)
    print("%d diagram(s) checked, %d failed" % (len(files), bad))
    return bad


# ----------------------------------------------------------------------------
# Self-test: the validator must reject deliberately broken diagrams
# ----------------------------------------------------------------------------
def mutate(rows, row, wave, data=None):
    r = copy.deepcopy(rows)
    r[row] = expand(wave, data)
    return r


def selftest(directory):
    good = {os.path.splitext(os.path.basename(p))[0]: load(p)
            for p in glob.glob(os.path.join(directory, "*.json"))}
    cases = [
        ("write takes effect one cycle early", "bus_write",
         lambda r: mutate(r, "SCR (state)", "==....", ["0x00", "0x55"])),
        ("wrong read value", "bus_read",
         lambda r: mutate(r, "rdata[7:0]", "=.=...", ["prev", "0x54"])),
        ("read data one cycle late", "bus_read",
         lambda r: mutate(r, "rdata[7:0]", "=..=..", ["prev", "0x55"])),
        ("irq falls late", "bus_sideeffect_lsr",
         lambda r: mutate(r, "irq", "1..0..")),
        ("wr and rd overlap", "bus_write",
         lambda r: mutate(r, "rd", "010...")),
        ("DR falls early", "bus_b2b_rbr",
         lambda r: mutate(r, "DR (LSR[0])", "1.0...")),
        ("addr held while idle", "bus_read",
         lambda r: mutate(r, "addr[2:0]", "x=.x..", ["7"])),
        ("second IIR read wrong", "bus_sideeffect_iir",
         lambda r: mutate(r, "rdata[7:0]", "=.==..", ["prev", "0xC2", "0xC2"])),
        ("OE not cleared by LSR read", "bus_sideeffect_lsr",
         lambda r: mutate(r, "OE (LSR[1])", "1.....")),
        ("reset value wrong", "bus_reset",
         lambda r: mutate(r, "rdata[7:0]", "x=.=..", ["0x00", "0x61"])),
    ]
    failed = 0
    for label, stem, f in cases:
        errs = validate(stem, f(good[stem]))
        ok = bool(errs)
        print("%-34s %s" % (label, "rejected (good)" if ok else "ACCEPTED (BAD)"))
        failed += not ok
    print("%d of %d broken diagrams rejected" % (len(cases) - failed, len(cases)))
    return failed


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if a != "--selftest"]
    d = args[0] if args else "spec/waveforms"
    rc = run(d)
    if "--selftest" in sys.argv:
        rc += selftest(d)
    sys.exit(1 if rc else 0)
