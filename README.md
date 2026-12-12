# 16550-Compatible UART with FIFO on AMD FPGA

| Item | Value |
|---|---|
| Programme | SSA IIT Bombay Chapter, Winter Semiconductor School 2026 (with Silicon Setu) |
| Project | I-2, 16550-compatible UART with 16-byte FIFOs |
| Document | Specification v1.0 (Week 1), audited against the PC16550D datasheet and the I-2 project description |
| Date | 12 December 2026 |
| Author | `Sanvi Majare` |
| Target | Board-independent RTL core; AMD Vivado and XSim on Windows 11. FPGA device and board-specific constraints are to be selected during implementation. |

A Verilog-based implementation of a **16550-compatible UART IP core** targeting AMD (Xilinx) FPGAs. The project focuses on implementing the UART register interface, configurable baud-rate generation, independent transmit and receive FIFOs, interrupt handling, and serial communication.

The design is being developed using **AMD Vivado and XSim**, with simulation-driven verification before FPGA hardware validation.

## Project Overview

The objective is to develop a UART peripheral based on the 16550 register architecture, providing a software-compatible interface for configuring and controlling serial communication.

### Key Features

- 16550-style register mapping with DLAB-based register banking.
- Independent 16-byte transmit and receive FIFOs.
- Configurable baud rate through divisor latches (DLL/DLM).
- 8-bit data transmission and reception.
- No parity, even parity, and odd parity.
- Receive-data-available, transmitter-holding-register-empty, and receiver-line-status interrupts.
- Interrupt identification and priority handling.
- Internal loopback mode.

The implementation prioritizes a modular, synthesizable RTL design and a self-checking simulation environment.

## Repository Structure

```text
.
├── spec/
│   ├── uart16550_week1_spec.md
│   └── waveforms/
│       ├── bus_reset.png
│       ├── bus_read.png
│       ├── bus_write.png
│       ├── bus_write_then_read.png
│       ├── bus_b2b_rbr.png
│       ├── bus_sideeffect_iir.png
│       └── bus_sideeffect_lsr.png
│
├── scripts/
│   ├── baud_table.py
│   └── validate_waveforms.py
│
├── rtl/
├── tb/
├── constraints/
├── results/
├── report/
│
├── README.md
└── LICENSE
```

## Specification

The current design specification is documented in [`spec/uart16550_week1_spec.md`](spec/uart16550_week1_spec.md).

It covers:

- UART architecture and design scope.
- Register map, access permissions, reset values, and register behaviour.
- Register-bus interface and timing waveforms.
- Baud-rate generation and divisor calculations.
- 16550 compatibility statement, supported functionality, and documented deviations.
- Verification traceability.

The waveform diagrams in `spec/waveforms/` illustrate register-bus transactions and relevant register side effects.

## Tools and Technologies

| Tool / Technology | Purpose |
|---|---|
| Verilog HDL | RTL design |
| AMD Vivado | RTL synthesis and FPGA implementation |
| XSim | Functional simulation |
| Python 3 | Baud-rate calculations and waveform validation |
| XDC | FPGA timing and pin constraints |

## Getting Started

### Prerequisites

- AMD Vivado with XSim.
- Python 3.x for the supporting scripts.

### Generate the Baud-Rate Table

Run the baud-rate calculation script:

```bash
python scripts/baud_table.py
```

### Validate Waveform Diagrams

Run the waveform validation utility:

```bash
python scripts/validate_waveforms.py
```

Refer to the individual scripts for their configuration and validation details.

## Development Roadmap

1. **Specification:** Define the register map, bus interface, baud-rate configuration, and compatibility requirements.
2. **RTL Design:** Implement the register bank, FIFOs, baud-rate generator, transmitter, receiver, and interrupt logic.
3. **Simulation and Verification:** Develop self-checking testbenches and verify register behaviour, FIFO operation, serial transmission/reception, and interrupt handling.
4. **FPGA Implementation:** Synthesize and implement the design, evaluate timing and resource utilization, and validate it on an available FPGA platform.

## Reference

- Texas Instruments, [PC16550D Universal Asynchronous Receiver/Transmitter](https://www.ti.com/lit/ds/symlink/pc16550d.pdf), Datasheet SNLS378C.

## Licence

Code, RTL, scripts and testbenches: Apache License 2.0 (SPDX identifier in every source file). Report, specification and figures: Creative Commons Attribution 4.0 (CC BY 4.0).

- **Documentation and original figures:** Licensed under the
  [Creative Commons Attribution 4.0 International (CC BY 4.0)](
  https://creativecommons.org/licenses/by/4.0/
  ) licence.
