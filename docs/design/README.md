# Design notes

These notes record how past milestones were designed and verified, in the order they were done. They describe the tree as it was at the time; the current state is in [architecture.md](../architecture.md), [roadmap.md](../roadmap.md), and [verification.md](../verification.md).

| Date | Note | Topic |
|------|------|-------|
| 2026-11-22 | [Posted-write cut-through](2026-11-22-posted-write-cut-through.md) | Gen2 write throughput: frame TLPs while payload is still arriving |
| 2026-11-23 | [Gen2 upstream, downstream, and Root Port](2026-11-23-gen2-up-dp-rc.md) | Port roles (EP, RC, USP, DSP) at Gen2 |
| 2026-11-23 | [Gen3 Endpoint](2026-11-23-gen3-ep.md) | First Gen3 outline, replaced by the next note |
| 2026-11-23 | [Gen3 then Gen4 Endpoint](2026-11-23-gen3-gen4-ep.md) | 128b/130b, equalization, and the Gen3/Gen4 Endpoint |
| 2026-11-24 | [Gen3 16-byte datapath: design](2026-11-24-gen3-16byte-datapath-design.md), [steps](2026-11-24-gen3-16byte-datapath.md) | Widening Gen3 to 16 bytes per cycle |
| 2026-11-24 | [Gen3 posted-write cut-through](2026-11-24-gen3-memwr-cut-through.md) | Gen3 write throughput |
| 2026-11-25 | [Gen3 USP, DSP, and RC](2026-11-25-gen3-usp-dsp-rc.md) | Port roles at Gen3 |
| 2026-11-25 | [Gen4 USP, DSP, and RC](2026-11-25-gen4-usp-dsp-rc.md) | Port roles at Gen4 |
| 2026-11-25 | [Gen4 Endpoint bitstream](2026-11-25-gen4-ep-bitstream.md) | 256-bit packers and the VCU118 / VMK180 Gen4 builds |
| 2026-11-25 | [Gen4 read and write throughput](2026-11-25-gen4-mem-perf.md) | Removing idle cycles on the Gen4 paths |
| 2026-11-25 | [Gen4 small-write packing](2026-11-25-gen4-small-memwr.md) | Packing the next header into a half-empty beat |
| 2026-12-18 | [Golden image](2026-12-18-golden-image.md), [plan](2026-12-18-golden-image-plan.md) | First hardware bring-up: VCU118 Gen2 x4 Endpoint (gates met in simulation and implementation; not yet on a board) |
| 2026-12-23 | [Gen3 link plan](2026-12-23-gen3-link-plan.md) | Standard 128b/130b link training, checked against AMD's Gen3 Root Port model (tasks 1 and 2 of 7 done) |
