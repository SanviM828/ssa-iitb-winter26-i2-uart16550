
#!/bin/bash

# Stop the script if any command fails
set -e

# Move to the I2_UART project directory
cd "$(dirname "$0")/.."

echo "Compiling LED blinker..."

# Compile the RTL and testbench
iverilog -g2012 \
    -o sim/led_blinker_sim \
    rtl/led_blinker.v \
    tb/tb_led_blinker.v

echo "Running simulation..."

# Execute the compiled simulation
vvp sim/led_blinker_sim

echo "Simulation completed."
