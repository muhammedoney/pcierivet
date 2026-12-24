# Rivet MAC — implementation follow-guide

**Audience:** anyone implementing or reviewing the Media Access Control inside `rivet_pcie_ctrl`.  
**Active sim coverage:** `MODE` EP, RC, USP, and DSP at Gen2, Gen3, and Gen4 x4. Default elaboration stays Gen2, `LANES` ∈ {1,2,4}, PIPE to the PG239-aligned `rivet_pipe_if`.
Gen5 is not started ([roadmap.md](roadmap.md), [gen-evolution.md](gen-evolution.md)). Gen1/Gen2 behavior stays on the 16-bit pipe.

This is the checklist doc for MAC work. PIPE signal meaning: [pipe-notes.md](pipe-notes.md). User IF: [pg213-interface.md](pg213-interface.md). DLL / FC: [dll.md](dll.md).

---

## 1. Where MAC sits

```text
  AXI-ST + cfg_mgmt (PG213-style)     ← user boundary
           │
     TL (Transaction) + Config Space
           │
     DLL (Data Link) — DLLP, ACK/NAK, LCRC, FC
           │
     ★ MAC ★  — LTSSM, ordered sets, lane/rate/power, PIPE adapter
           │
         PIPE                             ← PHY boundary
           │
     rivet_pcie_phy_* → PG239 (PCS+PMA: 8b/10b, elastic buffer, SerDes)
```

| Owns | Does **not** own (Gen2 / Original PIPE) |
|------|----------------------------------------|
| LTSSM + timers (sim-abbreviated OK) | 8b/10b encode/decode |
| TS1/TS2 / SKP / EIOS / FTS / … generation & detect | Elastic buffer |
| **Scrambler / descrambler** (see [§6.1](#61-scrambling-mac-owned-not-yet-implemented)) | Serial / PMA |
| **STP/SDP/END framing + byte striping** across Lanes | AXI-ST user ports (TL) |
| PIPE command/status driving | Message Bus / LPC PIPE |
| DLL ↔ MAC framing + control sideband | LCRC / sequence numbers (DLL) |
| `cfg_ltssm_state` / link status toward user | |

Scrambling and framing are **Physical Layer** duties, so in Rivet they are MAC
work even though they carry DLL payload. Base spec §4.2.3 puts scrambling
"prior to the 8b/10b encoding" on TX and descrambling "after 8b/10b decoding" on
RX; since PG239 owns 8b/10b, whatever we place on `txdata` must already be
scrambled and whatever arrives on `rxdata` is still scrambled.

---

## 2. Locked LTSSM encodings (PG213 `cfg_ltssm_state[5:0]`)

Use these **exact** values in `rivet_pkg` / `rivet_ltssm` so status ports and UVM match UltraScale+ IP conventions:

| Code | State | Gen2 Phase 1 |
|------|-------|--------------|
| `6'h00` | Detect.Quiet | **Yes** |
| `6'h01` | Detect.Active | **Yes** |
| `6'h02` | Polling.Active | **Yes** |
| `6'h03` | Polling.Compliance | Stub / later |
| `6'h04` | Polling.Configuration | **Yes** |
| `6'h05` | Configuration.Linkwidth.Start | **Yes** |
| `6'h06` | Configuration.Linkwidth.Accept | **Yes** |
| `6'h07` | Configuration.Lanenum.Accept | **Yes** |
| `6'h08` | Configuration.Lanenum.Wait | **Yes** |
| `6'h09` | Configuration.Complete | **Yes** |
| `6'h0A` | Configuration.Idle | **Yes** |
| `6'h0B` | Recovery.RcvrLock | **Yes** (after L0 errors / speed change) |
| `6'h0C` | Recovery.Speed | **Yes** (Gen1→Gen2 and Gen2→Gen1; mutual TS bit 7) |
| `6'h0D` | Recovery.RcvrCfg | **Yes** |
| `6'h0E` | Recovery.Idle | **Yes** |
| `6'h10` | **L0** | **Yes — success gate** |
| `6'h11`–`6'h14`, `6'h16` | (reserved / other in PG213 tables) | Ignore until needed |
| `6'h15` | Tx_L0s | **Minimal** (see [§2.1](#21-minimal-aspm-and-speed-downshift)) |
| `6'h17` | L1.Entry | **Minimal** |
| `6'h18` | L1.Idle | **Minimal** |
| `6'h20` | Disabled | **Yes** (Upstream: received TS Disable Link → EIOS → Detect. Downstream: L0 request → Recovery with the bit set → Disabled, TS1 while the request is high, then EIOS and Detect) |
| `6'h21`–`6'h26` | Loopback.* | Later |
| `6'h27` | Hot_Reset | **Yes** (Upstream: received TS Hot Reset bit → Detect. Downstream: L0 request → Recovery with the bit set → Hot Reset, held while the request is high) |
| `6'h28`–`6'h2B` | Recovery.Equalization.* | **Gen3+ only** |

Canonical type: `typedef enum logic [5:0] { ... } rivet_ltssm_state_e;`

Primary EP training ladder for smoke:

```text
Detect.Quiet → Detect.Active → Polling.Active → Polling.Configuration
  → Configuration.Linkwidth.* → Lanenum.* → Complete → Idle → L0
```

Polling.Active advances on eight consecutive TS1 or TS2 Ordered Sets with
Link and Lane numbers PAD (after 1024 transmitted TS1s). The TS2 alternative
is what lets a Gen2 port finish training against a partner that has already
entered Polling.Configuration.

### 2.1 Minimal ASPM and speed downshift

**Recovery.Speed downshift.** `rivet_ltssm` enters `Recovery.Speed` from `Recovery.RcvrCfg` when
both sides set TS rate-ID bit 7 and this side wants a change too: `want_speed_chg` (rate Gen1,
partner Gen2-capable), `want_gen3` (rate Gen1 or Gen2, partner Gen3-capable), `want_gen4` (rate Gen3,
partner Gen4-capable) or `want_downshift` (rate Gen2, the partner asks). `Recovery.Speed` sets PIPE
`Rate` to the highest rate that both sides advertise, in one step; 16.0 GT/s is reached only from
8.0 GT/s. The TS speed-change bit is sent for both directions; at most one speed change per Recovery visit (`speed_chg_done`, cleared in L0 / Detect)
so a peer that always sets bit 7 cannot bounce the rate.

**Minimal ASPM (directed).** Inputs `aspm_l0s_req_i` / `aspm_l1_req_i` are level requests, tied to 0
in `rivet_mac`. No ASPM capability / Link Control register policy, no latency accounting.

| From | Condition | Sequence |
|------|-----------|----------|
| L0 | `aspm_l1_req` (priority) | EIOS → `L1.Entry` (`0x17`) → `L1.Idle` (`0x18`, EI, P1) |
| L0 | `aspm_l0s_req` | `Tx_L0s` (`0x15`): EIOS → EI, `powerdown=P0s` |
| `Tx_L0s` | `!aspm_l0s_req` | N_FTS FTS (partner N_FTS, min 4) → L0 |
| `L1.Idle` | `!aspm_l1_req` | `Detect.Quiet` (full retrain, not `Recovery`) |

RX errors / `RxValid` loss are not monitored inside `Tx_L0s` / L1. The UVM peer keeps its trained
state while the DUT is in P0s, resumes numbered TS1s after a transmitter idle in P0 (Recovery.Speed),
and restarts training on any other full-EI.

**PM-initiated L1 and L2/L3 Ready.** `rivet_dll` runs the power-management handshake (5.3.2). In
D3hot it takes the link to L1, once per D3hot visit; after the PME_TO_Ack TLP has gone out it takes
the link to L2/L3 Ready. It waits until the TL has been quiet for 64 cycles and every TLP is Acked,
then blocks new TLPs and repeats PM_Enter_L1 or PM_Enter_L23 until the partner's PM_Request_Ack.
`pm_enter_l1` / `pm_enter_l23` then take the LTSSM from L0 to `L1.Entry`:

| From | Condition | Sequence |
|------|-----------|----------|
| L0 | `pm_enter_l1` | EIOS → `L1.Entry` (`0x17`) → `L1.Idle` (`0x18`, EI, P1) |
| L0 | `pm_enter_l23` | EIOS → `L1.Entry` (`0x17`) → `L2.Idle` (`0x19`, EI, P1) |
| `L1.Idle` (PM) | all lanes idle, then any lane leaves Electrical Idle | `Recovery.RcvrLock` |
| `L2.Idle` | all lanes idle, then any lane leaves Electrical Idle | `Detect.Quiet` |

PCLK keeps running and P2 is not used. LinkUp holds in `L2.Idle`. On LinkUp 0, `rivet_dllp_tx`
and the MAC input buffer drop any DLLP held from the old link, so InitFC1 comes first on the next
one (3.3.1).

**EQ TS1 and EQ TS2.** At 2.5 and 5.0 GT/s a Downstream Port that wants 8.0 GT/s sends these, with
bit 7 of symbol 6 set and a Transmitter Preset in bits 6:3. `rivet_mac_os_rx` counts them like the
standard ones and keeps the preset of the last EQ TS2 for each lane (`rx_eq_preset`). Equalization starts
from it. `scripts/sim_os_rx_eq.ps1` checks this.

**When 5.0 GT/s does not hold.** A `Recovery.RcvrLock` timeout at 5.0 GT/s, just after the speed
change or later, goes to `Recovery.Speed` and back to 2.5 GT/s. A timeout there goes to `Detect.Quiet`
(4.2.6.4.1). A failure at 8.0 GT/s or above is in [Link equalization](#link-equalization). `Detect.Quiet` lasts at least 1 ms when the PHY has to return to 2.5 GT/s or leave P0:
the rate change comes first, then P1, then receiver detection. The Recovery, Hot Reset and Disabled
timeouts count twice as many PCLK cycles above 2.5 GT/s, where PCLK is twice as fast.
`scripts/sim_ltssm_rate.ps1` checks this.

**Waking the PHY.** Out of Detect, L1 and L0s the LTSSM takes one step at a time: TxDetectRx low
for 8 clocks without a PhyStatus, then P0, then Electrical Idle until every used lane has reported P0
with PhyStatus. Only then does it send its first ordered set. From L1 and L0s it also waits until the
PHY has reported the low-power state. The LTSSM shows Detect.Active, L1.Idle or Tx_L0s until the PHY
is ready. If the PHY reports nothing, the LTSSM goes on after 1 ms. On the way down, P1 or P0s starts
in the same clock as Electrical Idle, after the last EIOS symbol. `scripts/sim_ltssm_rate.ps1` checks
the steps, and `rivet_pipe_power` checks them at the PIPE pins in every UVM test.

**Leaving L0 between packets.** A Recovery trigger or an L1 request in L0 is held (`rec_pend`).
`tx_pkt_hold` stops new packet starts, and the LTSSM leaves L0 once the MAC is no longer inside a
packet (`tx_pkt_busy`), so every TLP ends with END (4.2.2).

---

## 3. Module split (target RTL)

Controller layout:

```text
rtl/pcie_ctrl/
  rivet_pkg.sv / rivet_pcie_ctrl.sv   # shared pkg + top
  mac/   # this layer
  dll/   # Data Link
  tl/    # Transaction + config
```

Under `rtl/pcie_ctrl/mac/` (names locked for follow-on slices):

| Module / package | Responsibility |
|------------------|----------------|
| `rivet_ltssm` | State machine, timers, power/rate requests, link_up / cfg_ltssm_state |
| `rivet_mac_os_tx` | Ordered-set / TS encoder → symbol stream to PIPE adapter |
| `rivet_mac_os_rx` | Symbol stream → OS/TS detect, Idle, DLLP/TLP unstripe, deskew hooks |
| `rivet_mac_rx_blk` (in `rivet_mac_os_rx.sv`) | 128b/130b data stream → DLLPs and TLPs; framing errors |
| `rivet_mac_scrambler` / `_descrambler` | Per-lane LFSR: 8b/10b (K/TS bypass) and 128b/130b, with the DC balance of a TS and the last symbols of a SKP set |
| `rivet_mac_lane_map` | Full reverse logical↔physical (optional Spec; product) |
| `rivet_mac_eq` | Link equalization at 8.0 and 16.0 GT/s: TS1 symbols 6 to 9, partner's requests, the PHY's equalization ports |
| `rivet_mac_pipe_adapter` | Pack/unpack `LANES` × `PIPE_DATA_WIDTH`; drive `rivet_pipe_if.mac` |
| `rivet_dll_mac_if` (pkg or SV IF) | DLL ↔ MAC streams + **control sideband** (may live under `dll/`) |
| (M2) `rivet_mac_framer` / `rivet_mac_deframer` | *(folded into os_tx/os_rx)* STP/SDP/END/EDB + striping |
| (M2) `rivet_mac_skp` | *(folded into `rivet_mac_os_tx`)* L0 SKP interval |

Keep Gen3+ block-framing and EQ **out** of Gen2 bodies; adapter may have dead ports.

---

## 4. DLL ↔ MAC contract (AXI-ST alone is **not** enough)

AXI-ST is for user TLPs at the **user** boundary. Between DLL and MAC use:

### 4.1 Payload streams (AXI-ST-*like* OK)

| Path | Content |
|------|---------|
| DLL_TX → MAC_TX | Framed DLLP/TLP bytes after LCRC (or pre-LCRC — pick one and document); SOP/EOP; type tag |
| MAC_RX → DLL_RX | Recovered DLLP/TLP bytes; SOP/EOP; error/abort flags |

### 4.2 Control sideband (required)

| Direction | Examples |
|-----------|----------|
| LTSSM → DLL | `link_up`, negotiated width/speed, “accept DLLP/TLP only in L0”, replay freeze |
| DLL → LTSSM | Replay timer expiry hint, unexpected NAK storm (policy later) |
| MAC_OS ↔ LTSSM | “Send TS1/TS2 with fields…”, “Saw N matching TS2 on lane0”, EIOS/FTS requests |
| MAC_RX → LTSSM | Deskew done, 8b/10b decode errors via RxStatus, loss of RxValid |
| FC / ACK | Visibility events; MAC may only forward — DLL owns credit math |

Define structs/enums in `rivet_pkg` or `rivet_dll_pkg` before wiring RTL.

---

## 5. PIPE duties checklist (Gen2)

See [pipe-notes.md](pipe-notes.md) for detail. MAC must:

1. **Detect:** P1 (or P2) + `txelecidle` + `txdetectrx`; wait `phystatus` + `rxstatus` present/absent.  
2. **Training:** Drive TS1/TS2 (and related OS) on `txdata`/`txdatak`; parse RX.  
3. **Idle:** Legal PowerDown × Detect × ElecIdle table only.  
4. **L0:** `powerdown=P0`, data path open to DLL; periodic **SKP** on TX.  
5. **Assist (PG239):** `as_mac_in_detect`, `as_cdr_hold_req` as LTSSM requires.  
6. **Leave idle:** Gen3 EQ ports, Message Bus, SerDes EB, `txdata_valid` block framing.

Rate: Gen2. Width: 16 bits/lane. PCLK: 250 MHz class (TB clock).

---

## 6. Ordered sets / symbols (Gen2 EP minimum)

Implement / scoreboard at least:

| Set | Role |
|-----|------|
| TS1 / TS2 | Polling + Configuration (+ Recovery later) |
| SKP | Clock compensation; EB in PHY |
| EIOS | Enter electrical idle / L0s/L1 entry sequences |
| FTS | Exit L0s (when L0s enabled) |
| COM / IDL characters | As required by OS definitions |

Field handling for EP: Link Number, Lane Number, N_FTS, Data Rate ID, Training Control bits — start minimal (enough for ×1 then ×2/×4 width negotiation).

### 6.1 Scrambling (MAC-owned)

Implemented in `rivet_mac_scrambler` / `rivet_mac_descrambler` (wired in `rivet_mac`).
Base spec §4.2.3 rules:

| Rule | Value |
|------|-------|
| Polynomial | `G(X) = X^16 + X^5 + X^4 + X^3 + 1` |
| Seed | `FFFFh`; TX LFSR re-initialises immediately after COM leaves it, RX LFSR every time a COM enters it on **any** Lane |
| Advance | 8 serial shifts per Symbol, **except SKP** (SKP does not advance it) |
| COM wrap | 16-bit PIPE: if COM is the second Symbol, classify SKP vs TS on the next cycle — do not assume TS |
| Bypass | All K codes; D Symbols inside TS1/TS2; Compliance and Modified Compliance patterns |
| Multi-lane | One LFSR per Lane |
| Enable | Always on from Detect; Disable Scrambling training-control bit not yet honored |

Logical Idle is scrambled `00h`. Configuration.Idle advances on eight consecutive
descrambled Idle Symbol Times. The LTSSM smoke peer scrambles its Idle stream so
the loop stays honest against a real Root Port.

### 6.2 Physical Layer gaps to close before/with DLL

| Item | State | Why the DLL needs it |
|------|-------|----------------------|
| Scrambler / descrambler | Present (M2 start) | §6.1; Config.Idle + every TLP/DLLP byte |
| STP / SDP / END / EDB framing | **SDP + STP ×1/×2/×4**; EDB → err beat | DLLP/TLP delimiters |
| Byte striping / un-striping | **DLLP striped** (STP later) | ×2/×4 |
| SKP scheduling in L0 (`rivet_mac_os_tx`) | **Done** | Gen1/Gen2 8b/10b: SKP OS every 1180–1538 Symbol Times (default 1400); never mid-packet / mid-OS; preempts Idle/DLLP at boundaries |
| Real lane-to-lane deskew | Hook only | Striped data reassembly |
| Descrambled-`00h` Idle detect | Done | `rivet_mac_os_rx` |

`rivet_mac_os_tx` / `rivet_mac_os_rx`: DLLP path untied when `pkt_en` (L0
`accept_dll_tlp`) for `LANES` ∈ {1,2,4}. Verilator: `scripts/sim_sdp_loop.ps1`.
### Data stream at 8.0 and 16.0 GT/s

128b/130b has no K-symbols. Packets are framed with tokens (Base 4.0, 4.2.2.3), each a whole number of DWs:

| Token | Symbols | Use |
|-------|---------|-----|
| STP | `{Length[3:0], Fh}`, `{parity, Length[10:4]}`, `{FCRC[3:0], Seq[11:8]}`, `Seq[7:0]` | Starts a TLP. Length counts DWs from the token through the LCRC. There is no END |
| SDP | `F0h ACh` | Starts a DLLP: six more bytes, no END |
| EDB | `C0h` × 4 | Right after a TLP: the TLP is nullified |
| EDS | `1Fh 80h 90h 00h` | Last DW of a data block when an ordered set comes next |
| IDL | `00h` | Between packets |

`rivet_mac_os_tx` sends EDS before each SKP set and before it leaves L0. `rivet_mac_rx_blk` checks each token. On a framing error it drops what follows up to the next ordered set and the LTSSM goes to Recovery.

The token equations match AMD's PCIe block: every STP token its Gen3 Root Port model sent in a recorded run has the length parity and FCRC that `rivet_stp_token` computes.

Ordered sets and scrambling at 8.0 and 16.0 GT/s follow Base 4.0, 4.2.2 to 4.2.7:

| Item | Rule |
|------|------|
| Sync header | `01` ordered set, `10` data |
| EIEOS | `00 FF` × 8 at 8.0 GT/s, `00 00 FF FF` × 4 at 16.0 GT/s. First block after Electrical Idle, after every 32 TS or FTS, and when a TS follows a data stream. Restarts the scramblers |
| SDS | `E1`, `55` × 15, before each data stream. A SKP set does not end the stream |
| Scrambler | x²³ + x²¹ + x¹⁶ + x⁸ + x⁵ + x² + 1, one seed per lane number. Data and TS symbols 1 to 15 are scrambled |
| TS symbols 10 to 13 | `4A` (TS1), `45` (TS2). The receiver needs all four to accept a TS |
| TS symbols 14 and 15 | The identifier, or `20 08` / `DF F7` when a lane has sent too many ones or zeros |
| SKP | `AA` × 12, `E1`, data parity and the LFSR value; every 372 blocks. The receiver accepts any length the PHY's elastic buffer produces |
| `TxDataValid` | Low for one cycle after every 64 PIPE words, counted from the first word after Electrical Idle. The PHY uses it to add the sync headers. The transmitter stops for that cycle, always between two blocks |

Not implemented: the Control SKP set that alternates with the standard one at 16.0 GT/s, and lane-to-lane deskew at the block rates.

### Link equalization

`rivet_mac_eq` runs the equalization of 4.2.3 at 8.0 and 16.0 GT/s, one instance of its logic for each lane. The LTSSM walks through `Recovery.Equalization` and asks it whether the lanes agree.

| Phase | Endpoint (Upstream Port) | Root Port (Downstream Port) | Timeout, Upstream / Downstream |
|-------|--------------------------|-----------------------------|-------------------------------|
| 0 | Sends the preset it starts with and its coefficients | – | 12 ms / – |
| 1 | Sends FS and LF | Sends FS and LF | 12 ms / 24 ms |
| 2 | Asks for the preset the partner already uses, and lets the PHY adapt its receiver | Applies what the partner asks for | 24 ms / 32 ms |
| 3 | Applies what the partner asks for | Asks for the preset the partner already uses, and lets the PHY adapt | 32 ms / 24 ms |

- TS1 symbols 6 to 9 have the standard format: phase and preset; FS, LF or the coefficients; the reject bit; even parity. A TS1 with wrong parity is dropped.
- The starting preset at 8.0 GT/s comes from the partner's EQ TS2s. Without one, or with a reserved value, it is preset 4.
- A request counts after two equal TS1s. Rivet applies a preset or legal coefficients through the PHY's `txeq_*` ports and then answers with the new values. It rejects a reserved preset or coefficients outside the rules of 4.2.3.1, and keeps its setting.
- A Root Port may leave out phases 2 and 3. Rivet as an Endpoint follows it.
- Each rate is equalized once after the link comes up, and again if the partner sent EQ TS2s before the change.
- If a phase times out, or `Recovery.RcvrLock` does at 8.0 GT/s or above, the link goes through `Recovery.Speed` back to the last rate that worked, or to 2.5 GT/s. It does not go to Detect.

`scripts/sim_mac_eq.ps1` checks this with an independent model of the partner and the PHY ports.

**Against AMD's Gen3 Root Port model** Rivet goes from 2.5 GT/s through equalization to L0 at 8.0 GT/s and exchanges TLPs, with the phases AMD's model uses by default (0 and 1) and with all four. No link with other silicon has been tried at 8.0 or 16.0 GT/s.

Known gaps at 8.0 and 16.0 GT/s:

| Item | Rivet today |
|------|-------------|
| Presets for 8.0 GT/s as a Downstream Port | Does not send EQ TS2s; the partner starts with its own default |
| Presets for 16.0 GT/s | Not taken from the partner's 8.0 GT/s EQ TS2s; Rivet starts with preset 4 |
| Asking for a better partner setting | Always keeps the partner's preset. The receiver adapts to it |
| Request to equalize again from L0 | Not followed |

**Narrow links.** A token starts on a DW of the stream: any symbol at x4, an even symbol at x2, symbol 0, 4, 8 or 12 of a block at x1. This also holds for an x4 port in an x2 or x1 link. `sim_mac_blk.ps1` checks it, and Rivet passes the traffic test with AMD's Root Port at x1 and x2 too, and with reversed lanes at x2 and x4.

---

## 7. Lane matrix

| `LANES` | Priority |
|---------|----------|
| 1 | First LTSSM + UVM proof |
| 2 | Same RTL; width negotiation + packing |
| 4 | Same; deskew / multi-lane TS checks |

All three are first-class parameters; do not hard-code ×1 in MAC datapath.

### 7.1 Negotiated width vs port width

`LANES` is **our port width**, not the width of the link partner. Two cases that
look alike behave very differently today:

| Case | Status |
|------|--------|
| Partner is **wider** than us (×16 Root Port, `LANES=4` Endpoint) | **Works.** All four of our Lanes detect a Receiver and get numbered; narrowing 16 → 4 is the Downstream Port's job. Covered by the ×4 smoke. |
| No Receiver on some Lanes at all | **Works.** Detect.Active's two-pass rule narrows `lane_en` to the Lanes that detected, and training continues on that subset. |
| Partner **configures fewer Lanes than we have** (×4 Endpoint, Root Port offers ×2 or ×1) | **Works.** Upstream narrows `lane_en` in Linkwidth.Start/Accept; unused Lanes go EI. `negotiated_width` and PCIe Cap Link Status NLW follow `lane_en`. |

Reproduce with the smoke / UVM peer configured narrower than the DUT port:

```text
# full width — partner configures all four Lanes
.\scripts\sim_ltssm_smoke.ps1 4 4
# narrow — partner offers ×2 of DUT ×4 → L0 @ negotiated_width=2
.\scripts\sim_ltssm_smoke.ps1 4 2
.\scripts\sim_questa.ps1 smoke_linkwidth_peer_x2_dut_x4 4
.\scripts\sim_questa.ps1 smoke_linkwidth_peer_x1_dut_x4 4
```

M3 (done): per-Lane shape flags from `os_rx`, Upstream Port `lane_en` narrowing
in Linkwidth.Start / Accept, peers that treat Idle / TS only on `peer_lanes`
(unused DUT Lanes sit in EI after narrow). `negotiated_width` follows `lane_en`.
Cfg Link Status NLW/CLS overlay from MAC trained width/speed.

### 7.2 Lane reversal (optional Spec, product requirement)

Full reverse of the enabled set only (`0..W-1` ↔ `W-1..0` on both TX and RX).
Arbitrary permute is rejected (timeout → Detect). Upstream detects reverse Lane#
from the Downstream peer, sets sticky `lane_reversed`, rewrites logical Lane# to
sequential, and remaps MAC↔PIPE via `rivet_mac_lane_map`.

```text
.\scripts\sim_questa.ps1 smoke_link_reversed_x4 4
.\scripts\sim_questa.ps1 smoke_link_reversed_x2 2
```

BFM Gen1 ×2 and ×4 serial pass NLW + Class A+B+C+E, including full pair reversal
(`-Reverse`: ×4 is 0↔3 and 1↔2, ×2 is 0↔1). ×1 serial is still open.

---

## 8. Gen2 default vs Gen3/4 in simulation (MAC-only)

| Area | Gen2 default | Gen3/4 in simulation |
|------|--------------|----------------------|
| Encoding | Logical 8b/10b OS (PHY encodes) | 128b/130b OS / sync header |
| LTSSM | Detect→…→L0, Recovery, Hot Reset, Disabled | Recovery.Equalization `0x28..0x2B` at 8 GT/s and again at 16 GT/s |
| PIPE width | 16 | 32 then 64 |
| EQ | Preset pins idle outside EQ | Phases 0 to 3 of the standard, see [Link equalization](#link-equalization). A margin nibble can drive `txmargin` |
| Rate change | Gen1↔Gen2 | Recovery.Speed through Gen3 and Gen4, plus PhyStatus |

Details: [gen-evolution.md](gen-evolution.md).

---

## 9. Status toward user / TB

Expose (dedicated ports or internal → top):

- `cfg_ltssm_state[5:0]` — table in §2  
- `link_up` (already stubbed) — assert in L0 when policy satisfied  
- Later: `cfg_negotiated_width`, `cfg_current_speed`, `cfg_phy_link_down`, etc. ([pg213-interface.md](pg213-interface.md))

UVM must use an **independent** PIPE peer (not a BFM that peeks DUT LTSSM).

---

## 10. Implementation milestones (follow in order)

### M0 — Types & IF (done skeleton)

- [x] `rivet_ltssm_state_e` with PG213 values (`rivet_pkg`)
- [x] `rivet_dll_mac_*` structs + `rivet_dll_mac_if`
- [x] `rivet_mac` / LTSSM / OS TX/RX / PIPE adapter stubs wired in `rivet_pcie_ctrl`
- [x] Lint green (`scripts/lint.ps1`) when Verilator available

### M1 — Gen2 ×1 Detect → … → L0 (RTL done)

Port/state/timer worksheet: [ltssm.xlsx](ltssm.xlsx) (regenerate with
`python scripts/gen_ltssm_xlsx.py`).

- [x] LTSSM inputs from PHY: `phystatus`, `rxelecidle`, `rxvalid`, `rx_detected` (fan out of pipe adapter)
- [x] `rivet_mac_timer` shared timeout counter, `LTSSM_TIMER_SCALE` shrinks 12 / 24 / 48 / 2 ms for sim
- [x] Per-lane TS detect + consecutive counters (8 RX) and TX counters (1024 TS1, 16 TS2)
- [x] `rate` = 2.5 GT/s during training, Gen2 capability advertised in the TS rate ID
- [x] `link_up` asserted in Configuration.Idle, not on L0 entry
- [x] OS TX field control: Link#/Lane#/PAD, N_FTS, rate ID, training control, lane mask
- [x] Gate: Verilator smoke reaches L0 for ×1/×2/×4 (`scripts/sim_ltssm_smoke.ps1`)
- [x] Questa UVM: Downstream PIPE peer → L0 (`ltssm_l0_gen2_x1/x2/x4`)

Known simplifications, all revisited in M2–M4:

| Area | Simplification |
|------|----------------|
| Scrambling | Not implemented at all — see [§6.1](#61-scrambling-mac-owned-not-yet-implemented); training is scramble-exempt, so this only shows up at Configuration.Idle against a real partner |
| Idle detection | Counts consecutive non-K Symbol Times rather than descrambled `00h`, which is what lets the unscrambled smoke agree with itself |
| Lane-to-lane deskew | `deskew_done` = every enabled Lane saw a TS in the same cycle; no per-lane skew correction |
| Lane numbers | Sequential 0..n-1 by default; **full lane reversal** (`0..W-1`↔`W-1..0`) supported on Upstream via `rivet_mac_lane_map` |
| Dual-EP BFM | Fixed: board is EP+RC; Downstream offers Link# at Linkwidth.Start |
| Recovery | Only `Recovery.RcvrLock` exists, and only so timeouts and RX errors cannot dead-end |
| EIOS | 4 symbols (2.5 GT/s form); the 8-symbol 5.0 GT/s form lands with Recovery.Speed |
| Multi-lane exits | Narrow partner: Upstream shrinks `lane_en` (see [§7.1](#71-negotiated-width-vs-port-width)) |

### M2 — Physical Layer datapath, then DLL stubs at MAC boundary

Prerequisites from [§6.2](#62-physical-layer-gaps-to-close-beforewith-dll):

- [x] `rivet_mac_scrambler` / `rivet_mac_descrambler` (per Lane, COM-seeded, SKP does not advance, K and TS bypass)
- [x] Scramble Logical Idle, and switch Idle detection to descrambled `00h`
- [x] Extend the smoke peer to scramble Idle so the loop stays honest
- [x] **SDP + END framing for DLLP on ×1/×2/×4** (`os_tx` / `os_rx`); SDP + 6 D-bytes + END; RX accepts STP/SDP on any enabled lane and either 16-bit symbol phase (`rivet_mac_sdp_loop_tb` lane 2)
- [x] Untie `dll_tx_ready_o` / `dll_rx_valid_o` for DLLP in L0
- [x] STP/EDB + byte striping / un-striping for ×2/×4 (TLP collect-then-emit; EDB nullifies)
- [x] L0 SKP OS every 1180–1538 Symbol Times in `rivet_mac_os_tx` (never mid-packet)
- [ ] Keep ×2/×4 packet smokes after striping lands

### M3 — Lane grow

- [x] Linkwidth / lanenum for ×2 then ×4 (`smoke_linkwidth_peer_x2_dut_x4`)
- [x] Peer ×1 on DUT ×4 (`smoke_linkwidth_peer_x1_dut_x4`)
- [x] Cfg Link Status NLW from trained `negotiated_width`
- [x] Full lane reversal TX+RX (`smoke_link_reversed_x4`, `smoke_link_reversed_x2`)
- [ ] Multi-lane packing tests

### M4 — Recovery / errors (still Gen2)

- [x] Recovery.RcvrLock → RcvrCfg → Idle → L0 (UVM `smoke_recovery_l0_gen2_x4`)
- [x] **Recovery.Speed** Gen1→Gen2 (EIOS + PIPE Rate + PhyStatus; UVM `smoke_recovery_speed_gen2_x4`)
- [x] Hot Reset / Disabled (UVM `smoke_hot_reset_gen2_x4`, `smoke_disabled_gen2_x4`)
- [x] RxStatus error → Recovery (UVM `smoke_rxstatus_err_gen2_x4`: peer injects `3'b100` with RxValid high)
- [ ] RxValid loss / RxStatus overflow stress beyond directed smoke
- [x] Gen2→Gen1 downshift (UVM `smoke_recovery_downshift_gen2_x4`)
- [x] Minimal ASPM Tx_L0s / L1 (UVM `smoke_aspm_l0s_gen2_x4`, `smoke_aspm_l1_gen2_x4`; forced requests)

### Later phases

- Gen2 TLP/DLL complete (Phase 2, closed)
- Gen2 Downstream / RC port roles (roadmap Phase 3, closed 2026-11-23)
- Gen3 and Gen4 x4 L0, MemWr, and CplD for EP, USP, DSP, and RC (Phases 4–7, closed)
- Phase 8 (closed 2026-11-25): RC config, directed Hot Reset and Link Disable at 8 GT/s and 16 GT/s, posted switch hop
- VCU118 + real PG239 (lab backlog)

---

## 11. Verification gates

Per [verification.md](verification.md) and workspace gates:

1. Verilator lint on touched RTL — `scripts/lint_lanes.ps1` covers ×1/×2/×4.  
2. `scripts/sim_ltssm_smoke.ps1 <lanes>` must reach L0 (hand-written PIPE peer, no UVM).  
3. Questa UVM smoke when installed; else note “UVM deferred — Questa not installed”.  
4. Vivado BFM optional — never replaces UVM.  
5. No GPL `pcievhost` sources in `rtl/` or `tb/uvm`.  
6. No MindShare PDF content committed; keep under `specs/`.

---

## 12. Non-goals (explicit)

- SerDes PIPE architecture in FPGA Rivet  
- Soft elastic buffer / 8b/10b codec in MAC for Gen2  
- PIPE Message Bus / LPC  
- Copying reference RTL or GPL VIP into the tree
- Treating AXI-ST as the only DLL↔MAC interface  

---

## 13. Related reading

| Doc | Why |
|-----|-----|
| [ltssm.xlsx](ltssm.xlsx) | LTSSM states, transitions, port list, timers, open findings |
| [pipe-notes.md](pipe-notes.md) | PIPE TX/RX, EB, PowerDown, RxStatus |
| [architecture.md](architecture.md) | Stack terminology |
| [roadmap.md](roadmap.md) | Phase order |
| [gen-evolution.md](gen-evolution.md) | Gen deltas |
| [pg213-interface.md](pg213-interface.md) | User/status ports |
| PCIe Base, PIPE, PG213, PG239 | External specifications (not redistributed) |
