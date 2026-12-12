# I-2: 16550-Compatible UART with FIFOs on an AMD FPGA

**Specification v1.0.** Register map, register bus, baud-rate generation and compatibility statement. Written before RTL development.

| Item | Value |
|---|---|
| Supporting files | Seven waveform diagrams in `spec/waveforms/*.png` (Section 4.5), `scripts/baud_table.py` (Section 5, Appendix A), `scripts/validate_waveforms.py` (Appendix B) |
| AI assistance | Drafted with AI assistance (Claude) and checked against the PC16550D datasheet. The author is responsible for every statement. Full disclosure: repository README. |

**Contents:** 0 Conventions and decisions · 1 Scope · 2 Architecture · 3 Register specification · 4 Register bus and timing · 5 Baud-rate generation · 6 Compatibility statement · 7 Verification traceability · 8 Source review and open items · Appendices A to C

---

## 0. Conventions and decisions

### 0.1 Authority order

1. **PC16550D datasheet** (TI SNLS378C, June 1995, revised May 2015): authority for register semantics, reset values, bit meanings, side effects.
2. **I-2 project description** (`I2-SSA_IITB_Winter_Projects_Description_and_Resources.pdf`): authority for scope, Level 1 / Level 2 split, the T01 to T16 test plan, acceptance criteria and the register-bus signal list.
3. **SSA Student Handbook** and **WSS Week-0 document**: authority for process, repository layout, licensing and submission. Where they conflict with the I-2 description, the I-2 description is followed and the conflict is listed in Section 8.

### 0.2 Classification key (used throughout)

| Tag | Meaning |
|---|---|
| **DS** | Specified by the PC16550D datasheet |
| **PROJ** | Required or delegated by the I-2 project description |
| **IMPL** | Implementation choice: the sources are silent. *Not* claimed as standard 16550 behaviour. To be checked during RTL development. |
| **DEV** | Deliberate deviation from the 16550 (listed in Section 6.3) |

### 0.3 Decision summary (provisional decisions are listed in Section 8.5)

| Topic | Decision | Documented in |
|---|---|---|
| Receive error handling | Per-character PE/FE/BI flags in the RX FIFO, reported for the head entry; OE is one sticky latch; LSR[7] = any stored error. Details the datasheet leaves open are labelled IMPL. | 3.4, I4, I6, I10 |
| MSR | Loopback mapping and delta bits implemented; modem pins and the modem-status interrupt are not (provisional) | 3.2, D1, I7, P4 |
| THRE interrupt | Datasheet set/clear rules implemented; the datasheet's one-character delay is not (provisional) | 3.5, D4, I5 |
| Character (16450) mode | No separate mode: the 16-entry FIFOs are always used (provisional) | D8, P3 |
| Reset values not given by the datasheet (DLL, DLM, SCR, RBR, THR) | DLL 0x36, DLM 0x00 (divisor 54, 115200 baud at 100 MHz), others 0x00 | 3.1, I3 |
| Empty RBR read, full THR write | Return 0x00 / discard | I1, I2 |
| Bus | Project-specific synchronous strobe bus, no chip select, one-cycle read latency | 4 |
| Baud generator | Divisor-based, 100 MHz reference, no NCO | 5 |
| T16 in simulation | Run at divisor 2 to keep simulation time practical | 5.4, U1, P7 |
| No physical board | Fallback in the project description (post-implementation timing simulation of the same test) applies | 8.5, P1 |

---

## 1. Scope

**Level 1 (mandatory baseline, PROJ).**
- All ten register entries at the standard offsets with DLAB banking.
- Separate 16-byte RX and TX FIFOs.
- 8 data bits with no parity, even parity or odd parity; one stop bit.
- Receive-data-available, transmitter-holding-register-empty and receiver-line-status interrupts, reported in datasheet priority order on one interrupt pin.
- Loopback mode.

**Level 2 (optional extensions, kept separate from Level 1).**
- Two stop bits (1.5 for 5-bit characters).
- 5 to 7 data bits.
- Receive character-timeout interrupt (IIR code 1100).
- A soft processor running a polled 16550 driver in C.
- *Further optional additions, not in the project's Level 2 list:* stick parity, transmit break, modem-status interrupt, a faithful 16450 character mode.

**Stretch (project description).** 921600 baud with the larger error reported; an AXI-Lite wrapper.

**Out of scope (listed as deviations).** DMA mode select, modem control pins (RTS, CTS, DTR, DSR, RI, DCD), RS-232 line drivers.

**Platform.** The core is board independent: one clock, one reset, the register bus, `rxd` and `txd`. Pin assignments, clock conditioning and reset polarity live in a board wrapper outside the core.

---

## 2. Architecture and parameters

```
                 +------------------------------ FPGA (AMD 7-series) ------------------------------+
                 |                                                                                  |
  Host PC        |   +----------------+   register bus    +-------------------------------+        |
 (Python +  txd->|-->| rxd sync (2FF) |                   |      16550 register block     |        |
  pySerial)      |   +-------+--------+   addr/wdata/     |  RBR/THR IER IIR/FCR LCR MCR  |        |
                 |           v            rdata/wr/rd     |  LSR MSR SCR  DLL/DLM  (DLAB) |        |
                 |   +-------+--------+  <------------->  +--------+--------------+-------+        |
                 |   |    Receiver    |   +-------------+          |              |                |
                 |   | (16x oversamp.)|-->|  RX FIFO    |----------+              |                |
                 |   +-------^--------+   | 16 x 11 bit |                         |                |
                 |           | tick16     +-------------+                  +------v-------+        |
                 |   +-------+--------+                                    | Interrupt    |-> irq  |
                 |   | Baud generator |   +-------------+                  | logic (IIR   |        |
                 |   | (DLL/DLM, CLK) |   |  TX FIFO    |<-----------------+ priority)    |        |
                 |   +-------+--------+   | 16 x 8 bit  |                  +--------------+        |
                 |           | tick16     +------+------+                                         |
                 |   +-------v--------+          |                                                |
  Host PC <-rxd--|<--|  Transmitter   |<---------+          +------------------------------+      |
                 |   +----------------+                     | Echo state machine (board    |      |
                 |                                          | demo only; plays the driver  |      |
                 |   ILA probe (hardware only) .........    | on the register bus)         |      |
                 |                                          +------------------------------+      |
                 +----------------------------------------------------------------------------------+
```

In simulation the **testbench plays the driver** on the register bus. On hardware the **echo state machine plays the driver**. Both use only the register bus (Section 4). No processor exists in Level 1 (PROJ).

**Design parameters**

| Parameter | Default | Meaning |
|---|---|---|
| `CLK_HZ` | 100000000 | System clock = baud-generator reference (PROJ: 100 MHz baseline; kept as a parameter, board independent) |
| `DIV_RESET` | 54 | Reset value of the divisor latches (IMPL, I3) |
| FIFO depth | 16 (fixed) | PROJ / DS |

**Core ports:** `clk`, `rst`, `addr[2:0]`, `wdata[7:0]`, `rdata[7:0]`, `wr`, `rd`, `irq`, `rxd`, `txd`. There are no modem pins and no chip select. Reset polarity and board reset conditioning live in a board wrapper outside the core.

---

## 3. Register specification (Deliverable A)

Conventions: R = read-only, W = write-only, R/W = read/write, RO0 = reads 0, writes ignored. Bit 0 is the least significant bit and the first bit serialised.

### 3.1 Address map

| Offset | DLAB | Register | Access | Reset (read after reset) | Class |
|---|---|---|---|---|---|
| 0 | 0 | RBR | R | 0x00 (datasheet: not reset) | DS / IMPL |
| 0 | 0 | THR | W | n/a | DS |
| 0 | 1 | DLL | R/W | **0x36** (`DIV_RESET` low byte) | PROJ-delegated / IMPL |
| 1 | 1 | DLM | R/W | **0x00** | PROJ-delegated / IMPL |
| 1 | 0 | IER | R/W | **0x00** | DS |
| 2 | x | IIR | R | **0x01** | DS |
| 2 | x | FCR | W | **0x00** (internal; not readable) | DS |
| 3 | x | LCR | R/W | **0x00** | DS |
| 4 | x | MCR | R/W | **0x00** | DS |
| 5 | x | LSR | R | **0x60** | DS |
| 6 | x | MSR | R | **0x00** (datasheet: xxxx0000, upper nibble follows inputs) | DS |
| 7 | x | SCR | R/W | **0x00** (project: your choice) | PROJ-delegated / IMPL |

Notes:
- The datasheet's address table (Table 2) lists the MODEM Control register with address bits "000"; this is a typographical error in the datasheet. Table 1 and the offset order place MCR at **offset 4**.
- FCR cannot be read because offset 2 reads IIR. FCR's reset state is observed through IIR[7:6]=00 (Section 8, C3).
- Offsets 2 to 7 are not affected by DLAB. DLAB=1 only re-maps offsets 0 and 1.

### 3.2 Register definitions

**RBR: Receiver Buffer Register** (offset 0, DLAB=0, R)

| Bits | Name | Reset | Description | Class |
|---|---|---|---|---|
| 7:0 | RBR | 0x00 | Head byte of the RX FIFO. **Each read pops one byte.** The new head's error flags then appear in LSR[4:2]. Reading an empty FIFO returns 0x00 with no side effect. | DS; empty read IMPL (I1) |

**THR: Transmitter Holding Register** (offset 0, DLAB=0, W)

| Bits | Name | Description | Class |
|---|---|---|---|
| 7:0 | THR | Byte pushed into the TX FIFO. THRE and TEMT go to 0 and a pending THRE interrupt is cleared. A write to a full TX FIFO is discarded. | DS; full-FIFO write IMPL (I2) |

**DLL / DLM: Divisor Latches** (offset 0 / 1, DLAB=1, R/W)

| Reg | Bits | Reset | Description | Class |
|---|---|---|---|---|
| DLL | 7:0 | 0x36 | Divisor bits 7:0 | DS (function); reset IMPL |
| DLM | 7:0 | 0x00 | Divisor bits 15:8 | DS (function); reset IMPL |

Divisor = DLM:DLL; baud = `CLK_HZ` / (16 x divisor). A write to either latch reloads the baud counter (DS). **Divisor 0 is reserved** (the datasheet says "not recommended"): no 16x ticks are produced (IMPL, I3). Divisors 1 to 65535 are accepted; the datasheet is inconsistent about the minimum (1 in the feature list, 2 in the programming text).

**IER: Interrupt Enable Register** (offset 1, DLAB=0, R/W)

| Bit | Name | Reset | Description | Class |
|---|---|---|---|---|
| 0 | ERBFI | 0 | Enable received-data-available interrupt (and timeout in Level 2) | DS |
| 1 | ETBEI | 0 | Enable transmitter-holding-register-empty interrupt | DS |
| 2 | ELSI | 0 | Enable receiver-line-status interrupt | DS |
| 3 | EDSSI | 0 | Stored and read back; **no modem-status interrupt exists (D1)** | DS (register) + DEV (function, D1) |
| 7:4 | - | 0 | RO0 | DS |

A disabled source is not indicated in IIR and does not drive `irq`; status registers still update.

**IIR: Interrupt Identification Register** (offset 2, R)

| Bit | Name | Reset | Description | Class |
|---|---|---|---|---|
| 0 | INT_n | 1 | 0 = interrupt pending, 1 = none | DS |
| 2:1 | ID | 00 | Interrupt code (table below) | DS |
| 3 | TIMEOUT | 0 | Always 0 in Level 1 (set with bit 2 for timeout in Level 2) | DS / DEV (D5) |
| 5:4 | - | 00 | Always 0 | DS |
| 7:6 | FIFOEN | 00 | Both bits = FCR[0] | DS |

| IIR[3:0] | Priority | Source | Cleared by | Class |
|---|---|---|---|---|
| 0001 | - | None | - | DS |
| 0110 | 1 (highest) | Receiver line status (OE, PE, FE or BI) | Read LSR | DS |
| 0100 | 2 | Received data available (FIFO count >= trigger level) | Read RBR until count < trigger | DS |
| 1100 | 2 | Character timeout | Level 2 | DS (not in Level 1) |
| 0010 | 3 | THR / TX FIFO empty | Read IIR if it is the reported source, or write THR | DS |
| 0000 | 4 | Modem status | Not generated (D1) | DS / DEV |

With FCR[0]=1 the values read as 0xC1, 0xC6, 0xC4, 0xC2; with FCR[0]=0 as 0x01, 0x06, 0x04, 0x02.

**FCR: FIFO Control Register** (offset 2, W)

| Bit | Name | Reset | Description | Class |
|---|---|---|---|---|
| 0 | FIFOEN | 0 | Stored; mirrored into IIR[7:6]. Changing it clears both FIFOs. **Bits 7:1 are only programmed when bit 0 is written as 1.** A write with bit 0 = 0 therefore clears FIFOEN and leaves RXTRIG unchanged (ignored while FIFOEN = 0) (I11). The 16-entry FIFOs are used regardless of this bit (D8). | DS / DEV; I11 |
| 1 | RXRST | 0 | Write 1: clear the RX FIFO and counters (self-clearing). The receive shift register is not cleared. | DS |
| 2 | TXRST | 0 | Write 1: clear the TX FIFO and counters (self-clearing). The transmit shift register is not cleared. | DS |
| 3 | DMA | 0 | Ignored (D2) | DEV |
| 5:4 | - | 00 | Reserved | DS |
| 7:6 | RXTRIG | 00 | RX trigger level: 00 -> 1, 01 -> 4, 10 -> 8, 11 -> 14 bytes. With FCR[0]=0 the effective trigger is 1. | DS / DEV (D8) |

**LCR: Line Control Register** (offset 3, R/W)

| Bit | Name | Reset | Level 1 behaviour | Class |
|---|---|---|---|---|
| 1:0 | WLS | 00 | Stored and read back. **The datapath is always 8 bits; WLS does not change it (D3).** | DS (register) + DEV |
| 2 | STB | 0 | Stored and read back. One stop bit always; the receiver checks the first stop bit only (DS). | DS + DEV (D3) |
| 3 | PEN | 0 | Implemented. 1 = parity generated and checked | DS |
| 4 | EPS | 0 | Implemented. With PEN=1: 1 = even, 0 = odd | DS |
| 5 | STICK | 0 | Stored only (D3) | DS + DEV |
| 6 | BREAK | 0 | Stored only; no transmit break (D3) | DS + DEV |
| 7 | DLAB | 0 | Implemented. 1 = offsets 0 and 1 reach DLL and DLM | DS |

The reset value 0x00 nominally encodes 5-bit characters. In Level 1 the UART still behaves as 8-bit before and after any LCR write.

**MCR: Modem Control Register** (offset 4, R/W)

| Bit | Name | Reset | Description | Class |
|---|---|---|---|---|
| 0 | DTR | 0 | Stored and read back; no pin (D1) | DS + DEV |
| 1 | RTS | 0 | Stored and read back; no pin (D1) | DS + DEV |
| 2 | OUT1 | 0 | Stored and read back; no pin (D1) | DS + DEV |
| 3 | OUT2 | 0 | Stored and read back; no pin (D1) | DS + DEV |
| 4 | LOOP | 0 | Implemented: local loopback (Section 3.3) | DS |
| 7:5 | - | 0 | RO0 | DS |

**LSR: Line Status Register** (offset 5, R)

| Bit | Name | Reset | Set when | Cleared when | Class |
|---|---|---|---|---|---|
| 0 | DR | 0 | A character enters the RX FIFO | RX FIFO empty | DS |
| 1 | OE | 0 | RX FIFO full and the next character completes (new character discarded; FIFO untouched) | **LSR read** | DS |
| 2 | PE | 0 | Head entry has a parity error | LSR read (head entry flag), or the entry is popped | DS |
| 3 | FE | 0 | Head entry's first stop bit was 0 | As PE | DS |
| 4 | BI | 0 | Head entry is a break character | As PE | DS |
| 5 | THRE | 1 | TX FIFO empty | A byte is written to THR | DS |
| 6 | TEMT | 1 | TX FIFO and shift register both empty | A byte is queued or shifting | DS |
| 7 | RXERR | 0 | At least one stored RX entry has PE, FE or BI (always 0 if FCR[0]=0) | LSR read, if no further errored entries remain | DS / DEV (D8) |

Writes to LSR are ignored (D6). The datasheet reserves them for factory test.

**MSR: Modem Status Register** (offset 6, R)

| Bit | Name | Reset | Non-loopback | Loopback (MCR.LOOP=1) | Class |
|---|---|---|---|---|---|
| 0 | DCTS | 0 | 0 | Set when MSR[4] changes | DS |
| 1 | DDSR | 0 | 0 | Set when MSR[5] changes | DS |
| 2 | TERI | 0 | 0 | Set when MSR[6] falls 1 -> 0 | DS |
| 3 | DDCD | 0 | 0 | Set when MSR[7] changes | DS |
| 4 | CTS | 0 | 0 | = MCR.RTS (bit 1) | DS |
| 5 | DSR | 0 | 0 | = MCR.DTR (bit 0) | DS |
| 6 | RI | 0 | 0 | = MCR.OUT1 (bit 2) | DS |
| 7 | DCD | 0 | 0 | = MCR.OUT2 (bit 3) | DS |

Outside loopback the modem inputs are tied inactive, so MSR[7:4] reads 0 (D1). The delta bits are cleared by an MSR read. No modem-status interrupt is generated (D1). Delta detection compares the *effective status* each clock, where effective status = loopback ? `{MCR3, MCR2, MCR0, MCR1}` : `0000`; toggling LOOP can therefore set deltas (IMPL, I7).

**SCR: Scratch Register** (offset 7, R/W): 8 bits, no effect on operation. Reset 0x00 (PROJ-delegated, documented).

### 3.3 Loopback (MCR.LOOP = 1)

(DS) The transmitter's serial output is looped into the receiver; `txd` is forced high (marking); `rxd` is disconnected; modem inputs are replaced by MCR[3:0] as in the MSR table. Transmit and receive interrupts remain fully functional (T15).

### 3.4 FIFOs and receive error model

| Item | Specification | Class |
|---|---|---|
| Depth | 16 bytes each (RX and TX) | PROJ / DS |
| RX entry | 11 bits: `{data[7:0], pe, fe, bi}` | DS (8 data + 3 error bits per byte) |
| TX entry | 8 bits | DS |
| Trigger levels | 1, 4, 8, 14 (FCR[7:6]) | DS |
| OE | One sticky latch, **not per entry**; cleared only by an LSR read; not part of RXERR | DS |
| Overrun | 17th character completes into a full FIFO: OE set, shifted character discarded, **first 16 bytes intact** (T10) | DS |
| LSR[4:2] | Flags of the **head entry**; 000 if empty | DS |
| LSR read | Returns the pre-clear value; then clears the head entry's pe/fe/bi, OE and `RLS_pend`. **Other entries' flags are untouched.** | DS (interpretation of the per-character wording of Section 8.6.3) |
| RXERR | OR of pe/fe/bi over all stored entries, evaluated after the head clear | DS |
| RBR read (pop) | New head's flags appear in LSR[4:2] immediately | DS (timing footnote) |
| `RLS_pend` | Set on OE, or when a pushed or exposed head entry has any flag; **cleared only by an LSR read (sticky)** | DS (Table 5) + IMPL (I6) |
| Pop before LSR read | The popped character's unread flags are discarded; `RLS_pend` stays set until the next LSR read | IMPL (I6) |
| FCR reset bits | RX reset: FIFO emptied, so DR=0, LSR[4:2]=000, RXERR=0; **OE and `RLS_pend` are left unchanged** (still cleared only by an LSR read) (I10). TX reset: FIFO emptied, THRE=1; TEMT depends on the shift register (T12). Neither shift register is cleared. | DS (FIFO and counters, shift register untouched); I10 |
| Break | BI=1 when start, data, parity (if enabled) and stop are all sampled 0; **one zero entry** loaded; next character accepted only after the line returns to marking and a valid start bit arrives | DS |
| Break flags | FE also set (stop bit sampled 0); PE evaluated normally | IMPL (I4) |
| Framing error | The receiver assumes the low stop bit was the next start bit and resynchronises (re-samples it) | DS (receiver behaviour, verified in simulation by T08) |

**Worked example (supplementary check S1).** The FIFO holds c1 (PE), c2 (clean), c3 (FE):

| Step | LSR[4:2] | RXERR | `RLS_pend` |
|---|---|---|---|
| Initial (c1 at head) | PE | 1 | 1 |
| Read LSR (returns PE; clears c1's flags) | 000 | 1 (c3 errored) | 0 |
| Read RBR (pop c1; head = c2) | 000 | 1 | 0 |
| Read RBR (pop c2; head = c3) | FE | 1 | 1 |
| Read LSR (returns FE; clears c3's flags) | 000 | 0 | 0 |

### 3.5 Interrupt behaviour

`irq = (RLS_pend & IER[2]) | (RDA & IER[0]) | (THRE_pend & IER[1])`: one active-high output, a level derived from registered state.

- **RDA** is level based: RX FIFO count >= effective trigger level. It needs no explicit clear.
- **IIR** reports the highest-priority source that is both enabled and pending: RLS, then RDA, then THRE.
- `irq` is a function of IER and the pending flags only. It is **not gated by MCR.OUT2** (the datasheet has no such gating; IMPL, I12).

| Event | `THRE_pend` | Class |
|---|---|---|
| THRE rises 0 -> 1 (FIFO drained, including after FCR TX reset) while IER[1]=1 | Set | DS (+ IMPL for TX reset, I5) |
| IER[1] rises while THRE=1 | Set | IMPL (I5): the datasheet says the interrupt occurs when the TX FIFO is empty but does not describe the enable edge |
| FCR[0] changes value while IER[1]=1 and THRE=1 | Set | DS ("first interrupt after changing FCR0 is immediate") |
| THR written | Clear | DS |
| IIR read **and THRE is the code reported** | Clear | DS |
| IER[1] written 0 | Clear and masked | DS |

Once cleared, `THRE_pend` does not reassert while THRE stays 1. It sets again only on a new THRE rise, an IER[1] rise, or an FCR[0] change. An IIR read that reports RLS or RDA leaves it pending. The datasheet's THRE delay quirk (about one character time) is **not** implemented (D4).

**T13 priority sequence** (all three pending, FIFO mode):

| Step | IIR read | Action |
|---|---|---|
| 1 | 0xC6 (RLS) | Read LSR |
| 2 | 0xC4 (RDA) | Read RBR until below trigger |
| 3 | 0xC2 (THRE) | Read IIR (clears it) |
| 4 | 0xC1 (none) | - |

**T14 mapping:** RLS clears on LSR read; RDA clears on an RBR read that drops the count below the trigger; THRE clears on an IIR read (if reported) or a THR write.

### 3.6 Side-effect matrix (each effect occurs exactly once, at the sampling edge)

| Bus operation | Effect |
|---|---|
| Read RBR | Pop; new head flags visible in LSR[4:2]; DR and RDA updated |
| Read IIR | Return code; clear `THRE_pend` **only if THRE was the code reported** |
| Read LSR | Return value; clear head entry's pe/fe/bi, OE and `RLS_pend`; RXERR re-evaluated |
| Read MSR | Return value; clear DCTS, DDSR, TERI, DDCD |
| Read DLL, DLM, IER, LCR, MCR, SCR | None |
| Write THR | Push (discard if full); clear `THRE_pend`; THRE=0, TEMT=0 |
| Write FCR | Per FCR table; FIFO-enable change or reset bits clear FIFOs; may set `THRE_pend` |
| Write IER | Store; IER[1] rise with THRE=1 sets `THRE_pend`; IER[1]=0 clears it |
| Write DLL / DLM | Store; reload baud counter |
| Write LCR, MCR, SCR | Store (MCR[3:0] and LOOP drive the MSR logic) |
| Write LSR, MSR | Ignored (D6) |

### 3.7 Standard initialisation sequence (informative; T04)

| Step | Bus write | Purpose |
|---|---|---|
| 1 | LCR <- 0x83 | DLAB=1, 8-bit |
| 2 | DLL <- 0x36, DLM <- 0x00 | Divisor 54 (115200 baud at 100 MHz) |
| 3 | LCR <- 0x03 (8N1); 0x1B even parity; 0x0B odd parity | DLAB=0 and line format |
| 4 | FCR <- 0x07 (trigger 1); 0x47 / 0x87 / 0xC7 for trigger 4 / 8 / 14 | Enable and reset FIFOs |
| 5 | IER <- 0x05 (RDA + RLS); 0x07 adds THRE | Enable interrupts |

**Board echo state machine (informative):** after the sequence above, loop: read LSR; if DR=1, read RBR; wait until LSR.THRE=1; write THR. Each read follows the one-cycle read latency of Section 4.

---

## 4. Register bus and timing (Deliverable B)

### 4.1 Interface choice

The I-2 project description specifies the processor-side interface as a **small synchronous bus**: a 3-bit address, 8-bit write data, 8-bit read data, a write strobe, a read strobe and one interrupt output (PROJ). It does not name AXI, APB or Wishbone.

| Option | Assessment for this project |
|---|---|
| **Simple strobe bus (`addr`, `wdata`, `rdata`, `wr`, `rd`, `irq`)** | **Selected.** It is what the project text specifies, it is trivial to drive from a testbench and from a small state machine, and it needs no handshake. |
| APB | Reasonable, but adds `psel`/`penable`/`pready` that the project does not ask for. Not used. |
| Wishbone | Used by the OpenCores reference core. More signals than needed. Not used. |
| AXI4-Lite | Listed in the project as a *stretch* wrapper around this core. Not used in Level 1. |

**This is a project-specific internal interface, not AXI, APB, Wishbone, or the 16550's native asynchronous bus (D7).** There is **no chip select** signal: `wr` and `rd` qualify the transaction. The core is selected by construction, since there is only one device on the bus.

### 4.2 Signals

| Signal | Dir (core) | Width | Description |
|---|---|---|---|
| `clk` | in | 1 | System clock; every signal below is synchronous to its rising edge |
| `rst` | in | 1 | Synchronous, active-high reset |
| `addr` | in | 3 | Register select (offsets 0 to 7 of Section 3.1) |
| `wdata` | in | 8 | Write data |
| `wr` | in | 1 | Write strobe |
| `rd` | in | 1 | Read strobe |
| `rdata` | out | 8 | Read data (registered) |
| `irq` | out | 1 | Interrupt, active high; level derived from registered state |

### 4.3 Protocol rules

| # | Rule | Class |
|---|---|---|
| R1 | Everything is sampled on the **rising edge of `clk`**. | IMPL |
| R2 | A **transaction** is one clock cycle in which `wr` or `rd` is high. The edge that ends that cycle is the **sampling edge**. A strobe held high for N cycles is N transactions. | IMPL |
| R3 | The master drives `addr`, `wdata`, `wr`, `rd` during the strobe cycle and holds them stable through the sampling edge. | IMPL |
| R4 | **Write:** at the sampling edge the register or side effect is updated. The new state is visible from the cycle after the sampling edge. | IMPL |
| R5 | **Read:** at the sampling edge the core captures the register value (selected by `addr`, using register state **before** that edge) into `rdata`, and performs the read's side effects at that same edge. `rdata` is **valid for one clock cycle after the sampling edge** (read latency = 1 cycle) and then holds until the next read. | IMPL |
| R6 | The bus accepts **one transaction per clock**, including back-to-back reads or a write followed immediately by a read. | IMPL |
| R7 | `wr` and `rd` must not be high in the same cycle. If they are, the write is performed and the read is ignored. | IMPL (I9) |
| R8 | When both strobes are low (idle) there are no side effects. `addr` and `wdata` are don't-care. | IMPL |
| R9 | **Reset:** if `rst` is high at a rising edge, every register takes its reset value at that edge, strobes are ignored, `rdata` resets to 0x00, `irq` is low. The first transaction may be driven in the first cycle in which `rst` is low. | DS (reset values) + IMPL |
| R10 | **Event ordering at one edge:** when an internal event (character received, FIFO drained, delta change) and a bus side effect coincide, a read returns the state before the edge; an internal "set" wins over a bus "clear" so that no event is lost; a FIFO push and pop at the same edge are both performed. | IMPL (I8) |
| R11 | `irq` is derived from registered state. It changes in the cycle after the edge that changes that state, with no extra latency. | IMPL |
| R12 | **Master capture rule:** for a read strobe in cycle *n*, `rdata` is valid in cycle *n*+1. A synchronous master registers it at the rising edge that ends cycle *n*+1 (E*n*+2); back-to-back reads present the next value at that same edge, so the capturing flop still sees the correct (old) value. | IMPL |

### 4.4 Timing conventions

Cycle *n* is the interval between rising edges E*n* and E*n+1*. Signals are driven just after E*n* and sampled at E*n+1*. In the figures a hatched region means don't care, and a labelled box is a valid value. The first label of `rdata` ("prev") stands for whatever an earlier read left there.

### 4.5 Waveforms

The following figures illustrate the synchronous register-bus transactions defined in Section 4. The diagrams cover write, read, back-to-back read, write-then-read, side-effecting reads of LSR and IIR, and reset behaviour. Tick *n* is the rising edge E*n*; cell *n* is the cycle E*n* to E*n*+1 (Section 4.4). Values such as 0x63 are examples chosen to make the bus-visible effects clear. Transitions are drawn slightly after the rising edge to represent clock-to-output delay.

**Figure 4.1: Write, SCR <- 0x55.**

![Write transaction](waveforms/bus_write.svg)

The strobe is high in cycle 1 and is sampled at E2. SCR changes at E2 and the new value is visible from cycle 2 (R4).

**Figure 4.2: Read, SCR (no side effect).**

![Read transaction](waveforms/bus_read.svg)

The strobe is high in cycle 1 and is sampled at E2. `rdata` takes the register value from before E2 and is valid in cycle 2 (read latency one cycle, R5). It then holds until the next read. The master registers it at E3 (R12).

**Figure 4.3: Back-to-back reads of RBR (side effect: pop).**

![Back-to-back RBR reads](waveforms/bus_b2b_rbr.svg)

The RX FIFO holds 0x41 and 0x42 before E1. The first read returns 0x41 and pops it at E2; the second returns 0x42 and pops it at E3. Each transaction pops exactly once and the bus accepts one transaction per clock (R6). DR (LSR[0]) falls at E3, when the FIFO becomes empty.

**Figure 4.4: Write followed immediately by a read of the same register.**

![Write then read](waveforms/bus_write_then_read.svg)

The write is sampled at E2 and takes effect at E2. The read strobe is in cycle 2 and is sampled at E3, so it sees the new value; `rdata` carries 0x55 in cycle 3.

**Figure 4.5: Side-effecting read, LSR (IER[2] = 1, overrun pending, one clean byte in the RX FIFO).**

![LSR read clears OE](waveforms/bus_sideeffect_lsr.svg)

The first read returns the value from before E2 (0x63: DR, OE, THRE, TEMT) and, at E2, clears OE and `RLS_pend`. `irq` falls at E2, in the same cycle in which `rdata` is valid (R11). A second LSR read in the next cycle is sampled at E3 and returns 0x61.

**Figure 4.6: Side-effecting read, IIR (IER[1] = 1, FIFOs enabled, THRE interrupt pending).**

![IIR read clears THRE interrupt](waveforms/bus_sideeffect_iir.svg)

The first read returns the code reported before E2 (0xC2) and clears `THRE_pend` at E2 because THRE was the reported source (Section 3.5); `irq` falls at E2. A second read sampled at E3 returns 0xC1 (nothing pending).

**Figure 4.7: Reset and first access.**

![Reset and first read](waveforms/bus_reset.svg)

`rst` is high in cycles 0 and 1 and is sampled high at E1 and E2. The registers take their reset values at E1, `rdata` becomes 0x00 and `irq` is low (R9). The read in cycle 2 is sampled at E3, with `rst` low, and returns the LSR reset value 0x60.

**Illegal case:** if `wr` and `rd` are both high in one cycle, the write is performed and the read is ignored (R7). The testbench never generates this; a protocol check flags it (B1).

### 4.6 Side-effect timing summary

| Quantity | Value |
|---|---|
| Write: effect visible | In the cycle after the sampling edge |
| Read: data valid | In the cycle after the sampling edge (**one-cycle latency**) |
| Read: side effects | At the sampling edge, once per transaction |
| Throughput | One transaction per clock |
| `irq` change | In the cycle after the edge that changes the pending state |
| Master samples `rdata` | During the cycle after the sampling edge; a synchronous master registers it at the edge that ends that cycle (R12) |

### 4.7 Testbench and RTL conformance requirements

The same protocol governs the testbench driver tasks, the RTL, and the board echo state machine.

- **Driver tasks (`bus_write`, `bus_read`):** change `addr`, `wdata`, `wr` or `rd` with non-blocking assignments just after the rising edge (or after a small delay), assert the strobe for exactly one cycle, and deassert it after the sampling edge.
- **Sampling `rdata`:** in the cycle after the sampling edge (for example on its falling edge, to avoid clock-edge races), or by registering it at the rising edge that ends that cycle (R12).
- **Back-to-back:** a driver that issues transactions in consecutive cycles must see correct results (R6).
- **Echo state machine:** must wait one cycle after a read strobe before using `rdata` and must not assert `rd` and `wr` together.
- **Protocol checks (to be implemented in the simulation testbench):**

| ID | Check |
|---|---|
| B1 | `wr` and `rd` are never high together |
| B2 | `rdata` changes only in a cycle following an `rd` sampling edge (or reset) |
| B3 | Each RBR read pops the RX FIFO exactly once |
| B4 | Each LSR/IIR/MSR read applies its side effects exactly once |
| B5 | `irq` equals the equation in Section 3.5 at every cycle |
| B6 | No state change occurs in idle cycles except from internal events |

The WaveDrom sources of the diagrams are listed in Appendix B.

---

## 5. Baud-rate generation (Deliverable C)

### 5.1 Mechanism (DS)

The 16550 baud generator divides its reference clock by a programmable 16-bit divisor and produces a **16x tick**: both transmitter and receiver run from it.

```
Baud rate = f_ref / (16 x divisor)         divisor = f_ref / (16 x baud)
divisor   = {DLM[7:0], DLL[7:0]}           (16 bits; DLL = low byte, DLM = high byte)
```

- **Transmit:** each bit lasts 16 ticks (T05).
- **Receive:** the line is passed through a two-flop synchroniser, the start bit is detected, and each bit is sampled on the 8th of its 16 ticks.
- A write to DLL or DLM reloads the baud counter (DS).

**Reference clock (PROJ).** The project description fixes the baseline at **100 MHz**, used as the baud-generator reference with conventional divisor-based generation. `CLK_HZ` is a parameter so the design can be adapted if the eventual FPGA platform requires another clock. A phase-accumulator (NCO) tick generator, which could emulate a 14.7456 MHz reference for exact 921600 baud, is **an alternative design consideration only**; it is not implemented unless a clear technical reason appears.

### 5.2 Baud table at `CLK_HZ` = 100 MHz

Divisors are rounded to the nearest integer. The tables between the markers below are generated by `scripts/baud_table.py` (Appendix A); `python scripts/baud_table.py --check spec/uart16550_week1_spec.md` confirms that they match the script output.

<!-- BAUD_TABLE_BEGIN -->
| Baud | Status | Exact divisor | Divisor | DLM | DLL | Actual baud | Error | Clocks per bit | Stop-bit sample drift (% of a bit) |
|---|---|---|---|---|---|---|---|---|---|
| 9600 | informational | 651.0417 | 651 | 0x02 | 0x8B | 9600.6 | +0.006% | 10416 | 0.1 |
| 19200 | informational | 325.5208 | 326 | 0x01 | 0x46 | 19171.8 | -0.147% | 5216 | 1.5 |
| 38400 | informational | 162.7604 | 163 | 0x00 | 0xA3 | 38343.6 | -0.147% | 2608 | 1.5 |
| 57600 | informational | 108.5069 | 109 | 0x00 | 0x6D | 57339.4 | -0.452% | 1744 | 4.7 |
| **115200** | **required** | **54.2535** | **54** | **0x00** | **0x36** | **115740.7** | **+0.469%** | **864** | **4.9** |
| **230400** | **required** | **27.1267** | **27** | **0x00** | **0x1B** | **231481.5** | **+0.469%** | **432** | **4.9** |
| 460800 | informational | 13.5634 | 14 | 0x00 | 0x0E | 446428.6 | -3.119% | 224 | 32.7 |
| 921600 | **stretch** | 6.7817 | 7 | 0x00 | 0x07 | 892857.1 | -3.119% | 112 | 32.7 |
<!-- BAUD_TABLE_END -->

These agree with the project description's table (54 -> 115741, +0.47%; 27 -> 231481, +0.47%; 7 -> 892857, -3.12%). The last column is the error multiplied by 10.5 bit times, the stop-bit sampling point of an 8E1 or 8O1 frame (9.5 for 8N1).

**Timing derived from the divisor** (one character is 10 bit times for 8N1 and 11 for 8E1 or 8O1):

<!-- BAUD_TIMING_BEGIN -->
| Baud | Ideal bit time (us) | Actual bit time (us) | 16x tick period (clocks) | 8N1 character (clocks / us) | 8E1 or 8O1 character (clocks / us) | Max characters per second (8N1) |
|---|---|---|---|---|---|---|
| 9600 | 104.167 | 104.160 | 651 | 104160 / 1041.60 | 114576 / 1145.76 | 960 |
| 19200 | 52.083 | 52.160 | 326 | 52160 / 521.60 | 57376 / 573.76 | 1917 |
| 38400 | 26.042 | 26.080 | 163 | 26080 / 260.80 | 28688 / 286.88 | 3834 |
| 57600 | 17.361 | 17.440 | 109 | 17440 / 174.40 | 19184 / 191.84 | 5734 |
| **115200** | **8.681** | **8.640** | **54** | **8640 / 86.40** | **9504 / 95.04** | **11574** |
| **230400** | **4.340** | **4.320** | **27** | **4320 / 43.20** | **4752 / 47.52** | **23148** |
| 460800 | 2.170 | 2.240 | 14 | 2240 / 22.40 | 2464 / 24.64 | 44643 |
| 921600 | 1.085 | 1.120 | 7 | 1120 / 11.20 | 1232 / 12.32 | 89286 |
<!-- BAUD_TIMING_END -->

**Divisor programming and simulation cost:**

| Divisor | Used for | `DLL` write | `DLM` write | Clocks per 8N1 character | Clocks for 10,000 back-to-back 8N1 characters |
|---|---|---|---|---|---|
| 54 | 115200 baud, reset value | 0x36 | 0x00 | 8640 | 86,400,000 |
| 27 | 230400 baud | 0x1B | 0x00 | 4320 | 43,200,000 |
| 7 | 921600 baud (stretch) | 0x07 | 0x00 | 1120 | 11,200,000 |
| 2 | fast simulation divisor (smallest value in the datasheet programming text) | 0x02 | 0x00 | 320 | 3,200,000 |

### 5.3 Error tolerance (analysis, estimate)

With a 16x tick and sampling at the middle of each bit, the sample point drifts by (error x bit-times from the start edge). The last sampled bit (stop bit) is 9.5 bit times from the start edge for 8N1 and 10.5 for 8E1/8O1. The last column of the table uses the worst case (10.5). A rough budget is that the drift must stay below half a bit minus about one 16x tick (about 6%), roughly 44% of a bit time, if the host is exact.

- **115200 and 230400:** about 5% drift, well inside the budget. The host adapter's own error adds to this; record which USB-serial adapter was used (PROJ; moot if the hardware test is replaced by the fallback, P1).
- **921600 (stretch):** about 33% drift is workable on paper but leaves little margin once the host adapter's error is included, so a clean result is not guaranteed. This is the "talking point" the project description asks to report.

### 5.4 Notes

- Divisor 0 is reserved (no ticks, IMPL). Divisors 1 to 65535 are accepted, but the datasheet's programming text gives 2 as the smallest divisor (C5), so **divisor 1 is not used in any required test**.
- The reset divisor is 54 (115200 baud at 100 MHz), parameter `DIV_RESET`.
- **Simulation:** T05 to T15 use the real divisors. T16 (10,000 random bytes with random gaps, loopback) uses divisor 2 in simulation to keep run time practical (3.2 million clocks for 10,000 back-to-back 8N1 characters, against 86.4 million at divisor 54); see Section 8.4 (U1) and Section 8.5 (P7).
- If `CLK_HZ` changes, rerun `python scripts/baud_table.py --update spec/uart16550_week1_spec.md`.

---

## 6. Compatibility statement (Deliverable D)

### 6.1 Statement (for the README and report)

**Short form (README).** This core implements a *subset* of the TI PC16550D register model at Level 1: the ten registers at offsets 0 to 7 with DLAB banking and the datasheet reset values, 16-byte transmit and receive FIFOs with receive trigger levels 1, 4, 8 and 14, per-character parity, framing and break flags, receiver-line-status, received-data-available and transmitter-holding-register-empty interrupts in datasheet priority on one `irq` output, loopback, and the divisor-latch baud formula. Characters are 8 bits with one stop bit and no, even or odd parity. It is **not** fully 16550 compatible: word length, stop-bit, stick-parity and break bits of LCR are stored but inactive, there are no modem pins or modem-status interrupt, no character-timeout interrupt, no DMA mode and no separate 16450 mode, and the processor interface is a project-specific synchronous bus rather than the 16550 bus. Every deviation is listed in Section 6.3 and every implementation-defined choice in Section 6.4.

**Full form.** This UART core follows the **PC16550D** register model (TI SNLS378C): the ten register entries at the standard offsets 0 to 7 with DLAB banking of offsets 0 and 1, the datasheet reset values for IER, IIR, FCR, LCR, MCR and LSR, 16-byte transmit and receive FIFOs with receive trigger levels 1, 4, 8 and 14, per-character parity/framing/break flags in the receive FIFO, the receiver-line-status, received-data-available and transmitter-holding-register-empty interrupts with datasheet priority and clearing rules on a single interrupt output, local loopback through MCR bit 4, and the divisor-latch baud formula. It is **partially** compatible: Level 1 implements 8-bit characters with one stop bit and none, even or odd parity only; LCR bits for word length, stop bits, stick parity and break are stored but have no effect (D3); there is no separate 16450 character mode (D8); there are no modem pins and no modem-status interrupt although MSR loopback mapping and delta bits are implemented (D1); DMA mode is ignored (D2); the character-timeout interrupt is not implemented (D5); the datasheet's THRE-interrupt delay is not implemented (D4); LSR and MSR writes are ignored (D6); the processor interface is a project-specific synchronous strobe bus (D7); receiver status timing is not cycle-accurate to the original (D9); and the baud generator uses the system clock as its reference (D10). Behaviour for which the datasheet is silent is listed as implementation-defined (I1 to I12) and is not claimed as standard 16550 behaviour. If a Level 2 extension is implemented, the corresponding deviation (D3, D5) is removed from the final statement and the extension is listed as implemented.

### 6.2 Compatibility classes

| Class | Items |
|---|---|
| **Implemented per the datasheet** (open details are IMPL, Section 6.4) | Register offsets and DLAB banking; reset values (IER 0x00, IIR 0x01, FCR 0x00, LCR 0x00, MCR 0x00, LSR 0x60, MSR 0x00 with its upper nibble driven by loopback only, see D1); 16-byte FIFOs, trigger levels, FCR reset bits; per-character RX error flags and RXERR semantics; overrun behaviour in FIFO mode; RLS, RDA and THRE interrupts with IIR codes, priority and clear rules; parity generation/checking; loopback and the MSR loopback mapping and delta bits; divisor formula and DLL/DLM |
| **Partial** | LCR (WLS, STB, STICK, BREAK stored only); FCR[0]=0 behaviour; MSR/modem-status chain (no pins, no interrupt); IER[3] stored only; THRE interrupt timing (the datasheet's delay is absent); receiver status timing |
| **Optional (Level 2)** | 5 to 7 data bits; two stop bits (1.5 for 5-bit); character-timeout interrupt; soft processor with polled C driver. Further additions (not in the project's list): stick parity, transmit break, modem-status interrupt, faithful 16450 mode |
| **Stretch** | 921600 baud; AXI-Lite wrapper |
| **Not supported** | DMA mode select (FCR[3]); modem pins RTS, CTS, DTR, DSR, RI, DCD; RS-232 drivers; RXRDY/TXRDY pins; BAUDOUT, RCLK, XIN and XOUT pins |

### 6.3 Deliberate deviations (DEV)

| ID | Deviation | Rationale |
|---|---|---|
| D1 | No modem pins. MCR[3:0] stored only. MSR[7:4] read 0 outside loopback. No modem-status interrupt; IER[3] stored with no effect; IIR is never 0000. MSR delta bits and loopback mapping are implemented. | Out of scope (PROJ). IER[3] stays readable so that a driver that writes it reads back the expected value. |
| D2 | FCR[3] (DMA mode select) ignored; no RXRDY/TXRDY. | Out of scope (PROJ). |
| D3 | LCR[1:0] (WLS), LCR[2] (STB), LCR[5] (stick) and LCR[6] (break control) are stored and read back but do not change behaviour: the datapath is always 8 bits with one stop bit, no stick parity, no transmit break. | Level 1 scope (PROJ); Level 2 adds word length and stop bits. |
| D4 | The datasheet's THRE-interrupt delay (about one character time in some cases) is not implemented. | Rare quirk, outside Level 1. |
| D5 | No character-timeout interrupt; IIR[3] always 0. | Level 2 (PROJ). |
| D6 | Writes to LSR and MSR are ignored. | The datasheet reserves LSR writes for factory test. |
| D7 | Register bus is a synchronous strobe bus with one-cycle read latency, not the 16550's asynchronous bus. | Project-specified interface (PROJ). |
| D8 | FCR[0]=0 does not select a separate 16450 character mode. The 16-entry FIFO is always used; FCR[0] is stored, mirrored in IIR[7:6], clears the FIFOs on change, forces the effective trigger to 1 and RXERR to 0. In the 16450 mode the datasheet overwrites RBR on overrun; this core does not. | Not required by the project; avoids an unrequired second mode. |
| D9 | The datasheet's receiver status/interrupt delays (3 RCLK cycles) are not reproduced; flags update on a synchronous-clock schedule. | Cycle-accurate analogue timing is not meaningful in an FPGA synchronous design. |
| D10 | Baud generator is clocked from the system clock (`CLK_HZ`); the receiver uses the same 16x tick; no separate XIN/RCLK/BAUDOUT. | Single-clock FPGA design (PROJ: 100 MHz). |

### 6.4 Implementation-defined behaviour (IMPL: sources silent)

| ID | Behaviour |
|---|---|
| I1 | RBR read when the RX FIFO is empty returns 0x00 with no side effect |
| I2 | THR write when the TX FIFO is full is discarded |
| I3 | Reset values of DLL/DLM, RBR, THR and SCR (the datasheet's master reset does not clear RBR, THR or the divisor latches, and does not list SCR); divisor 0 reserved (no ticks); divisors 1 to 65535 accepted |
| I4 | A break entry also sets FE, and PE is evaluated normally |
| I5 | Exact THRE set/clear edges, including the IER[1] rise (enable edge) and FCR TX reset. A byte written to an idle transmitter moves from the TX FIFO to the shift register on a 16x tick boundary, so THRE stays 0 for at least one 16x tick (provisional; the datasheet's 8 to 24 BAUDOUT-cycle delays are not reproduced, D9) |
| I6 | `RLS_pend` is sticky until an LSR read; a pop before the LSR read discards the popped character's unread flags |
| I7 | MSR delta bits follow the effective modem status (loopback ? MCR[3:0] mapping : 0000) every clock, so toggling MCR.LOOP can set deltas. If an MSR read and a delta event coincide at one edge, the delta stays set (R10) |
| I8 | Same-edge event ordering: internal set wins over bus clear; simultaneous push and pop allowed |
| I9 | `wr` and `rd` in the same cycle: write wins, read ignored |
| I10 | FCR RX reset empties the FIFO and clears DR, LSR[4:2] and LSR[7], but leaves OE and `RLS_pend` set until the next LSR read |
| I11 | An FCR write with bit 0 = 0 clears FIFOEN (clearing both FIFOs if it was 1) and does not reprogram RXTRIG, which keeps its value but is ignored while FIFOEN = 0 |
| I12 | `irq` is not gated by MCR.OUT2 |

These are to be checked against the datasheet and, as a secondary reference only, the OpenCores `uart16550` core during RTL development. They are not claimed as standard 16550 behaviour.

### 6.5 Driver-compatibility notes (informative)

The project's goal is that an existing 16550/8250 driver works unchanged. The following is the author's understanding of how a generic Linux 8250 driver probes a port. **It is not taken from the supplied sources**; it should be checked against the driver source before it is relied on, and it does not extend the claim made in Section 6.1.

| Typical probe step | Supported by | Test |
|---|---|---|
| Write and read back patterns through the scratch register | SCR read/write (Section 3.2) | T02 |
| Loopback probe: set MCR.LOOP with OUT2 and RTS high, expect MSR[7:4] = 1001 | MSR loopback mapping (Section 3.2: DCD = OUT2, CTS = RTS) | S2 |
| FIFO detection: write FCR[0] = 1, expect IIR[7:6] = 11 | IIR[7:6] = FCR[0] (Section 3.2) | T01, T04 |

The `ns16550a` device-tree compatible string cited in the project description identifies the register model such a driver expects.

---

## 7. Verification traceability

The test plan **T01 to T16 is unchanged** (I-2 project description). Supplementary checks S1 to S3 are additional, ungraded, and do not renumber anything.

| Test | Checks | Spec section |
|---|---|---|
| T01 | Reset values of IER, IIR, FCR (via IIR[7:6]), LCR, MCR, LSR | 3.1 |
| T02 | Every writable register stores and returns data (DLL, DLM, IER, LCR, MCR, SCR; THR via loopback to RBR) | 3.2 |
| T03 | DLAB banking of offsets 0 and 1 | 3.1, 3.2 |
| T04 | Standard initialisation sequence works unmodified | 3.7 |
| T05 | Transmit one byte, 16 ticks per bit, parity bit if enabled | 5.1, 3.2 (LCR) |
| T06 | Receive one byte into the RX FIFO; DR set | 3.4 |
| T07 | Even/odd parity generated and checked; PE | 3.2 (LCR), 3.4 |
| T08 | Framing error and break | 3.4 |
| T09 | 100 back-to-back bytes arrive intact | 3.4 |
| T10 | 17th byte: overrun, first 16 intact | 3.4 |
| T11 | Receive trigger levels 1, 4, 8, 14 | 3.2 (FCR), 3.5 |
| T12 | FCR reset bits empty the FIFOs and update LSR | 3.4 |
| T13 | IIR codes in priority order | 3.5 |
| T14 | Interrupt clearing by LSR read, data read, IIR read | 3.5, 3.6 |
| T15 | Loopback: bytes return on the receiver with `txd` high | 3.3 |
| T16 | 10,000 random bytes with random gaps through loopback, 0 errors | 5.4, 8.4 (U1) |
| S1 | Multiple errored characters in the RX FIFO; head-of-FIFO flags and RXERR | 3.4 worked example |
| S2 | MSR loopback mapping and delta bits (DCTS, DDSR, TERI, DDCD) | 3.2 (MSR) |
| S3 | THRE edge cases: enable with THRE=1; IIR read clears; THR write clears; re-assert on drain; FCR[0] change | 3.5 |

---

---

## 8. Source review and open items

### 8.1 Cross-check against the PC16550D datasheet

| Topic | Datasheet reference | Result |
|---|---|---|
| Register addresses and DLAB mapping | Table 2, Section 8.6.1 | Consistent. Table 2 typo for MCR noted; MCR is at offset 4. |
| Bit maps of all registers | Table 1 | Consistent |
| Reset values | Table 3 | Consistent. DLL/DLM/RBR/THR/SCR resets are IMPL (datasheet does not reset them). |
| LCR | 8.6.2 | Implemented subset; remaining bits stored (D3) |
| LSR | 8.6.3 | Per-character flags, OE latch, RXERR per datasheet |
| FCR and trigger levels | 8.6.4 | Consistent; DMA bit ignored (D2) |
| IIR and interrupt priority | 8.6.5, Table 5 | Consistent; timeout and modem-status not generated (D5, D1) |
| IER | 8.6.6 | Consistent; bit 3 stored only (D1) |
| MCR and loopback | 8.6.7 | Consistent |
| MSR and delta bits | 8.6.8 | Consistent; no interrupt generated (D1) |
| Baud generator | 8.5.1 | Consistent; datasheet minimum divisor text is inconsistent (1 vs 2) |
| FIFO interrupt modes | 8.4.1 | Consistent except the THRE delay (D4) and timeout (D5) |

### 8.2 Cross-check against the I-2 project description

| Requirement | Result |
|---|---|
| All ten register rows at standard offsets with reset values | Met (Section 3) |
| 16-byte RX and TX FIFOs, trigger levels | Met |
| 8 data bits; none/even/odd parity; one stop bit | Met |
| Three interrupt types in datasheet priority order on one pin | Met |
| Loopback | Met |
| Register bus: 3-bit address, 8-bit write/read data, write and read strobes, one interrupt output | Met; no chip select added (Section 4) |
| Documented bus waveform | Met (Section 4.5) |
| Baud table with 100 MHz, 115200, 230400 (921600 stretch) | Met (Section 5) |
| Compatibility statement listing every deviation | Met (Section 6) |
| Level 2 and stretch kept separate from Level 1 | Met (Section 1) |
| T01 to T16 unchanged | Met |
| Timing, hardware loopback, ILA match, rebuild Tcl | Later project stages; hardware criteria use the fallback (Section 8.5, P1) |
| OpenTitan UART comparison | Report deliverable, later |

### 8.3 Contradictions and ambiguities found in the source documents

| ID | Finding | Handling |
|---|---|---|
| C1 | **Hardware baud rates differ.** The Student Handbook's acceptance table gives 115200 and **921600**; the Week-0 document says "two baud rates"; the I-2 description gives 115200 and **230400** with 921600 as stretch. | I-2 description followed (P8). 921600 is still tabulated (Section 5). |
| C2 | **Process differences.** Report length: Handbook two pages or fewer, I-2 description a three-page outline. Review points: Handbook one check-in at the end of Week 2; I-2 description and Week-0 document end of Week 1 and Week 3. | Three-page report provisionally (P2); schedule as in the I-2 description. |
| C3 | **"FCR reads the datasheet value"** in the acceptance criteria, but FCR is write-only (offset 2 reads IIR). | FCR reset observed through IIR[7:6]=00 (T01). |
| C4 | **"Every register has a read/write test"** while some registers are read-only (RBR, IIR, LSR, MSR) or write-only (THR, FCR). | Interpreted as: a write test for write-only registers (THR observed via loopback, FCR via IIR[7:6] and FIFO behaviour), a read test for read-only registers, and read/write for the rest. |
| C5 | **Datasheet inconsistencies:** minimum divisor 1 (features list, timing table) vs 2 (programming text, Section 8.5.1); Table 2 lists MCR at address bits 000, which is a typographical error. | Divisors 1 to 65535 accepted; divisor 1 not used in any required test; MCR at offset 4. |
| C6 | **Cosmetic:** the Handbook's tool table mentions "T-2" and "T-5" and "six of the ten projects" (a longer catalogue); the Week-0 example repository name uses `i5`; the two documents name the programme slightly differently ("Semiconductor Student Alliance" / "Students Semiconductor Alliance"). | No effect. Repository name: `ssa-iitb-winter26-i2-uart16550`. |
| C7 | **The Handbook's I-2 page is an abridged version.** Its acceptance table has "corner cases: at least 5 pass" and no T01 to T16 test plan, no register-bus section, no baud table, no schedule and no marking scheme. Its difficulty is "Low", the I-2 description says "low to medium". | The I-2 description is followed (T01 to T16). The five corner cases (back-to-back, overrun, framing, parity, break) are covered by T07 to T10. |
| C8 | **Hardware repeat of T09 to T11.** The I-2 test plan says T09 to T11 are repeated on hardware, but the hardware procedure is an echo test driven by a polled state machine; receive-trigger interrupts (T11) are not observable that way except on the `irq` pin or in the ILA. | T09 and T10 map to the 10,000-byte echo test; T11 on hardware is limited to `irq` behaviour in the ILA if hardware is available (P1). |

### 8.4 Unresolved technical issues (not blocking the specification)

| ID | Issue | Plan |
|---|---|---|
| U1 | **T16 run time.** At divisor 54, one 8N1 character is 8640 clocks, so 10,000 characters is about 86.4 million clocks plus gaps: slow in xsim. At divisor 2 (the smallest value in the datasheet's programming text) it is 320 clocks per character (3.2 million clocks). Divisor 1 is avoided because the datasheet is inconsistent about it (C5). | Run T16 at divisor 2 in simulation (the logic being tested is baud independent) and T05 to T15 at the real divisors; state this in the report (P7). |
| U2 | **Post-implementation timing simulation (hardware fallback)** needs a chosen device, a top-level wrapper and XDC constraints. | Device selection during the implementation stage (P6). |
| U3 | **921600 margin** is thin (about 33% drift on paper). | Stretch goal; report as a talking point. |
| U4 | **Day-0 hardware tasks** (blink-LED on a board, serial port from Python) cannot be completed without a board. | Tool installation and simulation flow are checked instead; the board-dependent steps are recorded as not applicable (P1). |
| U5 | **IMPL choices** (I1 to I12) need checking during RTL development against the datasheet and, as a secondary reference, OpenCores. | RTL and verification stages. |

### 8.5 Provisional decisions

These are decisions the sources do not settle. Each is recorded so that it can be revisited without hunting through the document.

| ID | Provisional decision | Revisit if |
|---|---|---|
| P1 | **No physical board.** The hardware acceptance criteria are replaced by post-implementation timing simulation of the same test, as the project description's fallback allows. The report states this. | A board becomes available. |
| P2 | **Report length:** three pages (I-2 description) rather than the Handbook's two. | The two-page limit is enforced. |
| P3 | **Character (16450) mode:** no separate mode; documented as D8. | A faithful 16450 mode is required. |
| P4 | **MSR:** loopback mapping and delta bits implemented, no modem-status interrupt, IER[3] stored only (D1). | Modem-status interrupt is added. |
| P5 | **Implementation-defined choices I1 to I12** as listed in Section 6.4; the datasheet is the first reference and OpenCores a secondary one. | RTL development shows a choice to be impractical. |
| P6 | **FPGA device:** an Artix-7 / Zynq-7000 class 7-series device, chosen for board-less implementation and timing results. The core itself is device independent. | A target board is chosen. |
| P7 | **T16 in simulation at divisor 2** instead of 54 (run time, U1). | Simulation time becomes acceptable at divisor 54. |
| P8 | **Hardware baud rates:** 115200 and 230400 required, 921600 stretch (C1). | The project requirements change. |

---

## Appendix A: Baud-table generator (reproducible)

`scripts/baud_table.py` (Apache-2.0) uses exact rational arithmetic and rounds the divisor to the nearest integer (halves up).

| Command | Purpose |
|---|---|
| `python scripts/baud_table.py` | Print the Markdown tables of Section 5.2 at 100 MHz, framed by the markers used in this file |
| `python scripts/baud_table.py --clk 50000000` | Same for another reference clock |
| `python scripts/baud_table.py --csv` | CSV output of the main table |
| `python scripts/baud_table.py --check spec/uart16550_week1_spec.md` | Verify that the tables in this file equal the script output |
| `python scripts/baud_table.py --update spec/uart16550_week1_spec.md` | Rewrite the marked tables in this file from the script |
| `python scripts/baud_table.py --selftest` | Assert the divisors, actual baud rates and errors printed in the I-2 project description, and recompute every row with plain floats |

## Appendix B: WaveDrom sources and validation

| Source (`spec/waveforms/`) | Figure |
|---|---|
| `bus_write.json` | 4.1 |
| `bus_read.json` | 4.2 |
| `bus_b2b_rbr.json` | 4.3 |
| `bus_write_then_read.json` | 4.4 |
| `bus_sideeffect_lsr.json` | 4.5 |
| `bus_sideeffect_iir.json` | 4.6 |
| `bus_reset.json` | 4.7 |

Render with `wavedrom-cli -i bus_write.json -s bus_write.svg` (or paste a JSON file into the WaveDrom editor). The SVG files in this repository were produced with `wavedrom-cli`; the PNG files were produced from the SVG files with CairoSVG.

`python scripts/validate_waveforms.py spec/waveforms` checks every diagram. It is not RTL. It expands each wave string cell by cell and checks (a) that `wr` and `rd` are never high together, that `addr` and `wdata` are valid during a strobe and don't-care when idle, that `rdata` changes only in the cell after a read strobe (or reset), and that state rows and `irq` change only in the cell after a transaction or reset; and (b) that the drawn `rdata`, register state, FIFO head, DR, OE, `RLS_pend`, `THRE_pend` and `irq` equal what a small model of Sections 3.4 to 3.6 and 4.3 predicts from the strobes, addresses and data drawn in the same diagram. `--selftest` additionally feeds the validator ten deliberately broken diagrams (a write taking effect one cycle early, a wrong read value, read data one cycle late, `irq` falling late, overlapping `wr`/`rd`, DR falling early, `addr` held while idle, a wrong second IIR read, OE not cleared by an LSR read, a wrong reset value) and requires all ten to be rejected.

## Appendix C: Revision history

| Version | Date | Change |
|---|---|---|
| 1.0 | 2026-12-12 | Week 1 specification: register map, register bus and waveforms, baud table, compatibility statement. Audited against the PC16550D datasheet (SNLS378C) and the I-2 project description. |

---

*End of specification. Specification text and figures: CC BY 4.0.*
