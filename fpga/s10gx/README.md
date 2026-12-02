# Stratix 10 GX controller compile

Quartus project for a compile check of the default Gen2 ×4 soft controller on the Stratix 10 GX FPGA Development Kit device. Gen3 and Gen4 x4 are closed in simulation; this project does not elaborate them.

| Item | Value |
|------|-------|
| Kit | Stratix 10 GX FPGA Development Kit |
| Device | 1SG280HU2F50E2VG |
| Top | `rivet_s10gx_ep` |
| What is compiled | `rivet_pcie_ctrl` (`MODE=EP`, `GEN=2`, `LANES=4`) plus `rivet_tl_pio_app` |

The part is the device Quartus ships with that kit. `clk`, `reset_n`, and `led` are virtual pins. `clk` is constrained at 4.000 ns, the Gen2 16-bit PIPE period. RX PIPE is held in electrical idle. Edge pins stay unassigned until a board name is confirmed.

This is not a bitstream for the slot, and it does not instantiate an H-tile PHY.

## Create and compile

From `cmd.exe`, at the repo root:

```text
fpga\s10gx\create_project.cmd
fpga\s10gx\impl.cmd
```

`create_project.cmd` writes `fpga/s10gx/build/rivet_s10gx.qpf` (gitignored). `impl.cmd` runs synthesis, fit, timing, and assembly, and prints each step in the console. Quartus also writes its own logs under `fpga/s10gx/build/`.
