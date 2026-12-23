# Performance

Simulated throughput of `rivet_pcie_ctrl` as an x4 Endpoint, measured in Questa against the UVM link partner. Last measured on 23 December 2026. No hardware measurements exist yet.

![Rivet x4 throughput versus payload size for Gen2, Gen3, and Gen4](perf-rq-sweep.svg)

## How it is measured

- The user clock is 4 ns (250 MHz). The user port is 64 bits at Gen2, 128 at Gen3, and 256 at Gen4, so its ceiling is 2000, 4000, and 8000 MB/s.
- Each point sends eight back-to-back TLPs of one payload size, from 4 to 4096 bytes.
- The link partner advertises unlimited credits and acknowledges every TLP, so flow control and the replay buffer are not the limit.
- `Max_Payload_Size` in Device Control is set to fit each payload. The replay timer limit follows it, so with a larger TLP the timer can expire while that TLP is still being sent, and the needless replays cost throughput.
- The Endpoint advertises a `Max_Payload_Size` of 1024 bytes. The 2048- and 4096-byte points show what the datapath can carry; a host will not configure payloads that large.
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
| 4 | 250 | 84 | 333 | 87 | 889 | 100 |
| 8 | 500 | 151 | 667 | 172 | 1778 | 200 |
| 16 | 800 | 276 | 1333 | 308 | 3556 | 348 |
| 32 | 1143 | 451 | 2000 | 557 | 4923 | 688 |
| 64 | 1455 | 715 | 2667 | 1008 | 6095 | 1231 |
| 128 | 1684 | 1020 | 3200 | 1590 | 6919 | 2032 |
| 256 | 1829 | 1296 | 3556 | 2197 | 7420 | 3241 |
| 512 | 1910 | 1499 | 3765 | 2702 | 7699 | 4676 |
| 1024 | 1954 | 1627 | 3879 | 3084 | 7847 | 5919 |
| 2048 | 1977 | 1699 | 3938 | 3303 | 7923 | 6804 |
| 4096 | 1988 | 1737 | 3969 | 3425 | 7961 | 7354 |

Every run finished with no UVM errors, and no sweep stalled on the user port or on flow-control credits. Read results can shift by a few cycles between runs, which shows mainly at the smaller sizes.

### Latency

Gen2 x4 reads, in user-clock cycles (4 ns) from the request to its completion:

| Payload | min | avg | max |
|---:|---:|---:|---:|
| 4 bytes | 55 | 58 | 63 |
| 4096 bytes | 1078 | 2880 | 4683 |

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
