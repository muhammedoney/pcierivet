# Stratix 10 GX H-tile Endpoint (DK-DEV-1SGX-H-A)

Gen2 ×4 Endpoint for the Stratix 10 GX H-tile development kit. The shell matches `rivet_pcie`: `rivet_pcie_ctrl` plus a family PHY. The PHY is the H-tile Native PHY in 16-bit PCIe PIPE mode, with an fPLL and the Reset Release IP.

| Item | Value |
|------|-------|
| Kit | DK-DEV-1SGX-H-A |
| Device | 1SG280HU2F50E2VG |
| Top | `rivet_s10gx_ep` |
| Controller | `rivet_pcie_ctrl` (`MODE=EP`, `GEN=2`, `LANES=4`, 16-bit PIPE) |
| PHY | `rtl/phy/stratix/rivet_pcie_phy_s10.sv` |
| Application | `rivet_tl_pio_app` (BAR0 Mem32). RQ/RC idle |

`rivet_pcie` is unchanged. That top takes `pclk` in, and this PHY produces `pclk` from the bonding-master `tx_clkout`.

## Pins

Lanes 0–3 of the PCIe edge. Set the kit width switch to ×4.

| Signal | Pin | I/O standard |
|--------|-----|--------------|
| `refclk` / `refclk(n)` | AK41 / AK40 | HCSL, 100 MHz |
| `perst_n` | AJ34 | 3.0 V LVCMOS, active-low |
| `tx_serial[0:3]` | BJ46, BF45, BG47, BE47 | High Speed Differential I/O |
| `rx_serial[0:3]` | BH41, BJ43, BG43, BE43 | High Speed Differential I/O |
| `led[0:3]` | B19, E17, D18, D19 | 1.8 V |

`led[0]` is `link_up`, `led[1]` is L0, `led[2]` is a heartbeat, `led[3]` is PIPE activity.

## Create and compile

From `cmd.exe`, at the repo root:

```text
fpga\s10gx\create_project.cmd
fpga\s10gx\impl.cmd
```

`create_project.cmd` writes `fpga/s10gx/build/rivet_s10gx.qpf` (gitignored). If the PHY wrappers are missing it runs `fpga/s10gx/ip/create_phy.tcl` and generates the three IP files. Those files stay under `fpga/s10gx/build/ip/` and are not committed. `impl.cmd` runs synthesis, fit, timing, and assembly.

The Reset Release IP is in the PHY wrapper. Its `ninit_done` output is what clears Quartus critical warning 20615.
