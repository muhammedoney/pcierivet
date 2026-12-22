# Target boards and PHYs

Rivet's controller ends at PIPE, so each board needs a vendor transceiver PHY that exposes a PIPE interface. This page lists the boards with a project in [`fpga/`](../fpga) and the PHY each one uses.

## Board order

| Priority | Board | FPGA | PHY | Project |
|----------|-------|------|-----|---------|
| 1 | AMD Virtex UltraScale+ **VCU118** (EK-U1-VCU118-G) | XCVU9P | PG239 on GTY | [fpga/vcu118](../fpga/vcu118) |
| 2 | AMD Versal Prime **VMK180** (EK-VMK180-G) | XCVM1802 | PG345 on GTY | [fpga/vmk180](../fpga/vmk180) |
| — | Intel Stratix 10 GX H-tile kit (DK-DEV-1SGX-H-A) | 1SG280HU2F50E2VG | H-tile Native PHY in PIPE mode | [fpga/s10gx](../fpga/s10gx) |
| — | Intel Agilex 7 I-Series kit (DK-DEV-AGI027-RA-B) | AGIB027R29A1E1VB | none (compile check only) | [fpga/agi027](../fpga/agi027) |

The VCU118 is the first bring-up target ([runbook](bring-up.md)). The VMK180 follows for the Versal family. The Versal Premium VPK180 is the later Gen5 path and has no project yet.

## VMK180

| Item | Value |
|------|-------|
| Vivado part | `xcvm1802-vsva2197-2MP-e-S` |
| PCIe edge | x8 connector. Rivet uses lanes 0–3 on quad 103 (`GTY_QUAD_X0Y3`) |
| Reference clock | `GTY_REFCLK_X0Y6` (W39/W40), 100 MHz |
| PHY | PG345 (`pcie_phy_versal`). The GT quad sits outside the PHY IP |
| Reset | Slot PERST# arrives on PMC MIO38, which the programmable logic cannot read directly. The shell uses push button SW4 as the reset until PERST# is forwarded from the processing system |

## VCU118

| Item | Value |
|------|-------|
| Vivado part | `xcvu9p-flga2104-2L-e` (board Rev 2.0 or later) |
| PCIe edge | x16 connector. Rivet uses lanes 0–3 (quad 227) |
| PHY | PG239 generated for VU9P |
| Reset | Slot PERST# on AM17, combined with CPU_RESET (SW5) |

PG239 can only be generated for a short list of devices (VU9P and VU3P with GTY, ZU9EG with GTH, KU040/KU115/VU440 with GTH). The VCU118 is the production kit built around one of them with a full PCIe edge connector.

## Intel boards

The Stratix 10 GX project pairs the controller with the H-tile Native PHY in 16-bit PIPE mode, an fPLL, and the Reset Release IP, on lanes 0–3 of the kit edge.

The Agilex 7 I-Series kit routes its PCIe edge to an R-tile, whose PIPE 5.1 SerDes interface is not the 16-bit PIPE the controller uses today. That project only compiles the controller with virtual pins and is not a slot bitstream.

## PHY wrappers in RTL

| Module | Vendor PHY | Board |
|--------|------------|-------|
| `rivet_pcie_phy_versal` | PG345, XCVM1802 | VMK180 |
| `rivet_pcie_phy_usplus` | PG239, VU9P | VCU118 |
| `rivet_pcie_phy_us` | PG239, KU040 / KU115 / VU440 | UltraScale (no board project) |
| `rivet_pcie_phy_s10` | H-tile Native PHY | Stratix 10 GX kit |

`rivet_pcie` selects the AMD wrapper with `FPGA_FAMILY` (0 = UltraScale+, 1 = UltraScale, 2 = Versal). In simulation the AMD wrappers are behavioral stubs; the board projects instantiate the generated vendor IP directly.
