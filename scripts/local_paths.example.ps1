# Example local tool paths for Windows PowerShell.
# Copy to local_paths.ps1 (gitignored), remove the # on the lines you need and
# change the paths. The scripts load local_paths.ps1 themselves.
# Setup guide: docs/verification-setup.md

# --- Questa (UVM regression) ---------------------------------------------------
# $env:QUESTA_HOME = "C:\questasim64_2024.1"
# $env:PATH = "$(Join-Path $env:QUESTA_HOME 'win64');$env:PATH"
# Optional: Questa's UVM sources (uvm-1.1d matches the built-in mtiUvm library).
# $env:UVM_HOME = Join-Path $env:QUESTA_HOME "verilog_src\uvm-1.1d"
# License, unless it is already set system-wide (use the variable your
# installation documents):
# $env:SALT_LICENSE_SERVER = "C:\path\to\license.dat"    # or port@server

# --- Vivado (AMD reference and gate-level runs only) ---------------------------
# $env:XILINX_VIVADO = "C:\Xilinx\Vivado\2024.2"
# Example designs, kept in gitignored in-repo copies by default:
# $env:RIVET_PG239_EX = Join-Path (Split-Path $PSScriptRoot -Parent) "third_party\xilinx_ip\pcie_phy_0_ex"
# $env:RIVET_PG213_EX = Join-Path (Split-Path $PSScriptRoot -Parent) "third_party\xilinx_ip\pcie4_uscale_plus_0_ex"
# Vivado simulation libraries compiled for Questa (scripts\compile_simlib_pg239.ps1):
# $env:RIVET_QUESTA_SIMLIB = "$HOME\vivado\pcie_phy_0_ex\pcie_phy_0_ex.cache\compile_simlib\questa"
# Where Vivado generated the examples, for scripts\sync_xilinx_examples.ps1:
# $env:RIVET_PG239_EX_SRC = "$HOME\vivado\pcie_phy_0_ex"
# $env:RIVET_PG213_EX_SRC = "$HOME\vivado\pcie4_uscale_plus_0_ex"
