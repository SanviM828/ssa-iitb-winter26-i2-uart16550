# I-2: 16550-Compatible UART with FIFOs on an AMD FPGA

**SSA IIT Bombay Chapter · Winter Semiconductor School 2026 · Project I-2**

A modular Verilog UART IP core based on the TI PC16550D register model, with independent 16-byte transmit and receive FIFOs. The design is developed and verified using AMD Vivado and XSim.

## Project status at a glance

| Area | Current status |
|---|---|
| RTL | Implemented: register block, baud generator, FIFOs, UART transmitter/receiver and interrupt logic |
| Week 3 simulation | T11–T14 passed; T15 passed; T16 passed with 10,000 bytes and 0 errors |
| FPGA implementation | Post-route core-mode implementation completed for `xc7z020clg400-1` |
| Timing at 100 MHz | Setup WNS **+2.250 ns**; hold WHS **+0.138 ns**; reported `check_timing` issue counts are zero |
| Timing qualification | Core-mode/out-of-context result under the current XDC assumptions; **not board-level timing signoff** |
| Hardware validation | Not yet demonstrated on a physical FPGA board |

> **Requirements and open decisions:** The handbook and I-2 project description remain authoritative. The P1–P8 items in the detailed specification are project-team proposals only; mentors have noted them but have not ratified them. Do not treat them as approved changes to the requirements.

## Implemented functionality

- 16550-style register map with DLAB banking (RBR/THR, DLL/DLM, IER, IIR/FCR, LCR, MCR, LSR, MSR and SCR).
- Independent 16-byte RX and TX FIFOs; RX trigger levels 1, 4, 8 and 14.
- Divisor-based baud generation using DLL/DLM and a 16x tick.
- 8-bit serial data with no parity, even parity or odd parity, and one stop bit.
- Receiver-line-status, received-data-available and transmitter-holding-register-empty interrupts, with IIR priority handling.
- Internal loopback mode.
- Project-specific synchronous register strobe bus (`addr`, `wdata`, `rdata`, `wr`, `rd`). The current top-level interface is **not AXI**.

The core implements a documented subset of the PC16550D behaviour. It is not a claim of complete PC16550D compatibility; supported features and deviations are documented in the specification.

## Repository structure

The following reflects the repository structure shared for this revision. Generated Vivado project files and untracked local files are intentionally not listed.

```text
.
├── constraints/
│   └── uart16550_timing.xdc
├── results/
│   ├── tb_baud_generator_sim_waveforms/
│   ├── tb_uart16550_sim_waveforms/
│   ├── tb_uart_fifo_sim_waveforms/
│   ├── tb_uart_interrupts_sim_waveforms/
│   ├── tb_uart_loopback_sim_waveforms/
│   ├── tb_uart_registers_sim_waveforms/
│   ├── tb_uart_rx_sim_waveforms/
│   ├── tb_uart_stress_sim_waveforms/
│   ├── tb_uart_tx_sim_waveforms/
│   └── timing/
│       ├── check_timing_post_route.rpt
│       ├── timing_status.txt
│       ├── timing_summary_post_route.rpt
│       ├── worst_hold_paths.rpt
│       └── worst_setup_paths.rpt
├── rtl/
│   ├── baud_generator.v
│   ├── uart16550_top.v
│   ├── uart_fifo.v
│   ├── uart_registers.v
│   ├── uart_rx.v
│   └── uart_tx.v
├── spec/
│   ├── Day0/LED_Blink/
│   ├── waveforms/
│   └── uart16550_week1_spec.md
├── tb/
├── .gitignore
├── LICENSE.md
├── README.md
└── THIRD_PARTY.md
```

The `results/` tree also contains the saved XSim waveform configurations for the individual testbenches. Full logs, screenshots and other evidence may be retained alongside these folders where present. Keep the tree synchronized with the files actually committed.

## RTL module overview

| RTL file | Responsibility |
|---|---|
| `uart16550_top.v` | Top-level integration of the UART core and register interface |
| `uart_registers.v` | Register bank, DLAB decode, FIFO control/status and interrupt logic |
| `uart_fifo.v` | FIFO storage and control |
| `baud_generator.v` | Programmable divisor-based 16x baud tick |
| `uart_tx.v` | Serial transmitter |
| `uart_rx.v` | Serial receiver and receive synchronisation |

## Simulation and verification

Functional simulation was performed using XSim. The testbenches are self-checking and print a `TB_RESULT` line when they finish. The following Week 3 results have been recorded:

| Testbench | Project test IDs | Coverage | Result |
|---|---|---|---|
| `tb_uart_interrupts` | T11–T14 | RX trigger levels 1/4/8/14, FIFO reset, IIR priority codes and interrupt clearing | **PASS** |
| `tb_uart_loopback` | T15 | Internal loopback operation | **PASS** |
| `tb_uart_stress` | T16 | 10,000 random bytes with random gaps; 10,000 received and 0 errors | **PASS** |

**T16 configuration note:** The recorded simulation used divisor 2 to reduce simulation time. This is proposal P7 in the specification and has not been ratified by the mentors. The simulation result must not be represented as a physical baud-rate test at 115200, 230400 or 921600 baud.

Additional testbenches cover the baud generator, FIFO, register block, receiver and transmitter. Their saved waveform configurations and available logs are retained under `results/`. A test should be claimed as passing only when its own log contains the corresponding `TB_RESULT: PASS` line.

### Re-running simulations

The repository tree currently shows the RTL, testbench and saved waveform directories, but does not show a committed simulation automation script or Vivado project file. To reproduce a test, open the Vivado project used for the work, ensure the RTL and corresponding testbench are added to the simulation fileset, set the relevant testbench as the simulation top, launch **Run Behavioral Simulation**, and execute `run all` in the XSim Tcl console. Confirm the `TB_RESULT: PASS` line in the transcript.

The `.wcfg` files can be opened in XSim to inspect the saved signal views. Simulator logs may contain machine-specific absolute paths such as `/home/...`; these are harmless execution-environment details and do not affect the simulation result. They need not be edited solely to remove those paths.

## FPGA implementation and timing

The current implementation run used:

- Top module: `uart16550_top`
- Target part used for the core-mode implementation: `xc7z020clg400-1`
- Clock target: 100 MHz
- Constraints file: `constraints/uart16550_timing.xdc`
- Post-route checkpoint: `build/vivado/core/post_route.dcp` (generated build artifact; not necessarily committed)

Recorded post-route core-mode timing:

| Metric | Result |
|---|---:|
| Setup WNS | **+2.250 ns** |
| Setup TNS | 0.000 ns |
| Hold WHS | **+0.138 ns** |
| Hold THS | 0.000 ns |
| Unconstrained internal endpoints | 0 |
| Missing input/output delay counts | 0 |
| Timing verdict | `met` |

The reports are saved under `results/timing/`. Review `timing_status.txt`, `timing_summary_post_route.rpt`, `check_timing_post_route.rpt`, `worst_setup_paths.rpt` and `worst_hold_paths.rpt`.

**Qualification:** This is a core-mode/out-of-context timing result under the present constraints. The report notes a source-clock-delay warning because the core-mode boundary budgets assume an ideal clock. No physical target board, board oscillator, pinout or external interface timing model has been confirmed. Therefore, the positive WNS/WHS values are not board-level timing signoff and do not establish physical UART operation.

The Vivado Tcl implementation/report scripts used during the run should be committed if the project requires a reproducible command-line rebuild. They are not shown in the repository tree above, so this README does not claim that a one-command rebuild is currently available.

## Detailed specification and references

The detailed specification is [`spec/uart16550_week1_spec.md`](spec/uart16550_week1_spec.md). It documents the register map, register-bus protocol and waveforms, baud-rate generation, compatibility statement, deviations, implementation-defined behaviour and T01–T16 verification traceability.

Primary technical reference: Texas Instruments, [PC16550D Universal Asynchronous Receiver/Transmitter](https://www.ti.com/lit/ds/symlink/pc16550d.pdf), datasheet SNLS378C.

## Open proposals (not ratified)

The detailed specification records proposals P1–P8 concerning board availability/fallback, report length, 16450 mode, MSR scope, implementation-defined choices, FPGA device, T16 divisor and hardware baud rates. These remain proposals pending written mentor clarification. Until then, continue to follow the handbook and project description. The proposals must not be described as mentor-approved decisions.

## AI-use statement

AI tools (including Claude and ChatGPT) were used for assistance with drafting and reviewing documentation and for technical discussion and debugging support. The project author reviewed the design and verification evidence and remains responsible for the submitted work and its correctness. AI-generated suggestions were not treated as authoritative requirements; the project documents and PC16550D datasheet remain the technical references.

## License

- RTL, scripts and testbenches: Apache License 2.0.
- Documentation and original figures: Creative Commons Attribution 4.0 (CC BY 4.0).

See [`LICENSE.md`](LICENSE.md) and [`THIRD_PARTY.md`](THIRD_PARTY.md) for licensing and third-party notices.
