# Performance

Simulated throughput of `rivet_pcie_ctrl` as an x4 Endpoint, measured in Questa against the UVM link partner. No hardware measurements exist yet.

![Rivet x4 throughput versus payload size for Gen2, Gen3, and Gen4](perf-rq-sweep.svg)

## How it is measured

- The user clock is 4 ns (250 MHz). The user port is 64 bits at Gen2, 128 at Gen3, and 256 at Gen4, so its ceiling is 2000, 4000, and 8000 MB/s.
- Each point sends eight back-to-back TLPs of one payload size, from 4 to 4096 bytes.
- The link partner advertises unlimited credits and acknowledges every TLP, so flow control and the replay buffer are not the limit.
- **Throughput is counted at the user AXI4-Stream port**: payload bytes accepted on RQ (writes) or delivered on RC (reads), divided by the user-clock cycles in the measurement window.

Because writes are counted where the user hands them over, a short burst can be accepted slightly faster than the link drains it: the controller buffers the tail while it is still being sent. That is why the largest Gen3 and Gen4 write points sit a little above the raw line rate (3938 MB/s and 7877 MB/s). Sustained wire throughput is lower than the line rate once TLP headers, LCRC, framing, and DLLPs are counted. Read numbers include the first request-to-completion round trip.

| Link | Raw data rate per direction |
|---|---|
| Gen2 x4, 5 GT/s, 8b/10b | 2000 MB/s |
| Gen3 x4, 8 GT/s, 128b/130b | 3938 MB/s |
| Gen4 x4, 16 GT/s, 128b/130b | 7877 MB/s |

## Results

64-bit-address memory writes (MemWr64) and reads (MemRd64), MB/s:

| Payload (bytes) | Gen2 write | Gen2 read | Gen3 write | Gen3 read | Gen4 write | Gen4 read |
|---:|---:|---:|---:|---:|---:|---:|
| 4 | 250 | 89 | 333 | 88 | 889 | 101 |
| 8 | 500 | 158 | 667 | 172 | 1778 | 205 |
| 16 | 800 | 286 | 1333 | 320 | 3556 | 360 |
| 32 | 1143 | 444 | 2000 | 577 | 4923 | 703 |
| 64 | 1455 | 711 | 2667 | 914 | 6095 | 1280 |
| 128 | 1684 | 1008 | 3200 | 1463 | 6919 | 2016 |
| 256 | 1829 | 1286 | 3556 | 2081 | 7420 | 3200 |
| 512 | 1910 | 1493 | 3765 | 2639 | 7699 | 4613 |
| 1024 | 1954 | 1623 | 3879 | 3030 | 7847 | 5851 |
| 2048 | 1977 | 1697 | 3938 | 3272 | 7847 | 6759 |
| 4096 | 1988 | 1736 | 3969 | 3408 | 7923 | 7327 |

Every run finished with no UVM errors. None of the write sweeps stalled on flow-control credits. The Gen4 write path held off the user port for 5 cycles at 2048 and 4096 bytes, which is why those two points level off.

### Latency

Gen2 x4 reads, in user-clock cycles (4 ns) from the request to its completion:

| Payload | min | avg | max |
|---:|---:|---:|---:|
| 4 bytes | 50 | 53 | 58 |
| 4096 bytes | 1074 | 2880 | 4686 |

At 4096 bytes the eight completions queue behind each other on the link, so the average and maximum include that queueing.

## Reproducing

```sh
scripts/sim_questa.sh perf_rq_memwr64_gen2_x4 4
scripts/sim_questa.sh perf_rq_memrd_gen2_x4 4
scripts/sim_questa.sh perf_rq_memwr64_gen3_x4 4
scripts/sim_questa.sh perf_rq_memrd_gen3_x4 4
scripts/sim_questa.sh perf_rq_memwr64_gen4_x4 4
scripts/sim_questa.sh perf_rq_memrd_gen4_x4 4
```

Each size prints one `PERF` line with the byte count, the cycle count, stall counters, and `mb_s`. The script picks the Gen3 or Gen4 datapath from the test name. On Windows use `scripts\sim_questa.ps1` with the same arguments.
