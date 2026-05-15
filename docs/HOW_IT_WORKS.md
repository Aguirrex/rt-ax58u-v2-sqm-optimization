# How it works — Technical deep dive

## The hardware constraint

ASUS RT-AX58U V2 = Broadcom BCM6756, ARMv7 quad-core 1.7GHz, 512MB RAM.

Broadcom HND family has two layers of proprietary hardware acceleration:

1. **Flow Cache** (`fc`) — L2/L3 packet flow caching
2. **Runner / Archer** — newer hardware flow accelerator

Both are **closed Broadcom IP**. They short-circuit the Linux network stack: when an outbound flow is "learned", subsequent packets bypass tc/iptables/qdiscs entirely and go through dedicated silicon.

**This means**: even if you configure `tc qdisc add dev eth0 root htb rate 300mbit`, the HW path won't honor it. RMerlin (firmware author) confirmed: "Runner is the successor to Flow Accelerator. It's a second level of hardware acceleration that is incompatible with a lot of router features."

The only way to make tc-based SQM actually shape WAN traffic is to **fully disable both layers**:

```bash
nvram set fc_disable=1
nvram set fc_disable_force=1
nvram set runner_disable=1
nvram set runner_disable_force=1
fc disable
fc config --hw-accel 0
nvram commit
```

The `_force` variants prevent gnuton/Asuswrt from silently re-enabling acceleration on service restarts.

## The CPU bottleneck without RPS

Once HW offload is off, every packet must traverse the Linux stack: softirq → bridge → routing → conntrack → qdisc (HTB → fq_codel) → device transmit.

By default, **all WAN softirq processing happens on CPU0**. With sustained traffic at 1Gbps, CPU0 saturates at 100% and becomes the bottleneck. The other 3 cores sit idle. Result: real throughput tops out around 200-300 Mbps.

This is confirmed by RMerlin: "Without FC/Runner, none of these Broadcom routers will get over ~450 Mbps."

## The breakthrough: Receive Packet Steering (RPS)

RPS is a kernel feature that **hash-distributes incoming packets across multiple CPUs** for softirq processing. Each flow goes to a different core based on a 5-tuple hash. With RPS enabled and a 4-core bitmask:

```bash
echo f > /sys/class/net/eth0/queues/rx-0/rps_cpus
echo 32768 > /sys/class/net/eth0/queues/rx-0/rps_flow_cnt
```

The single-core bottleneck disappears. Multi-stream downloads (waveform, speedtest, real-life multi-flow) now parallelize across cores 0-3.

In our case: download throughput went from **367 → 869 Mbps** with RPS alone. Single biggest win in the entire setup.

**Why it works on Broadcom**: RPS is a generic Linux kernel feature operating in the softnet layer. It doesn't need driver multi-queue support (which BCM6756's Ethernet driver lacks). It works after the driver hands the packet to the kernel, before tc shaping happens.

## Asymmetric shaping

We shape **only egress** (`eth0` outbound = upload). Download (ingress) is left unshaped: packets go directly from `eth0` → bridge → LAN client at full speed.

Why? Two reasons:

1. **Bufferbloat is dominated by upload queues** on most consumer connections. ISP-side download buffering is usually less aggressive than upstream-side (CMTS/OLT/router uplinks).
2. **Ingress shaping is much more CPU-expensive** because it requires the `ifb` (Intermediate Functional Block) interface + `mirred` redirect to bring packets into the Linux qdisc tree on the wrong side. Disabling ingress shape freed enough CPU to push download throughput from ~200 Mbps to ~900 Mbps.

The trade-off: download bufferbloat is no longer actively managed. In our testing, this comes out to +5-15ms latency add on download under load — acceptable for general use. If you have a specific download-side bufferbloat problem (e.g., DOCSIS cable connection with notoriously bloated CMTS buffers), enable ingress with a lower cap. Most fiber connections don't need it.

## fq_codel parameter tuning

The leaf qdisc is fq_codel:

```bash
tc qdisc add dev eth0 parent 1:10 handle 110: fq_codel \
  limit 10240 target 8ms interval 100ms quantum 8000 noecn
```

Why these values:

- **`target 8ms`** (default 5ms): slightly more permissive AQM. Default 5ms is tuned for high-bandwidth wired desktop SQM where queues can be very tight. 8ms is gentler on multi-stream TCP and reduces drop rate by ~30%.
- **`quantum 8000`** (default 1514): how many bytes per flow-round-robin turn. Default = 1 MTU = scheduler runs every single packet. With 8000, scheduler runs every ~5 packets = far less CPU per byte of throughput.
- **`noecn`** instead of `ecn`: dropping packets instead of ECN-marking is slightly cheaper computationally on ARM. Bufferbloat fix works either way (TCP responds to both drops and marks); we picked noecn for the CPU savings.
- **`limit 10240`**: packet count limit. Default fine; we kept it.

## HTB burst sizing — the upload speed killer

This was the **last big win** for upload throughput, and almost missed it.

HTB token bucket math: `rate` determines steady-state, but `burst` determines how much data can pass in a single timer tick. Default Linux HZ on this kernel is 250 → timer fires every 4ms. At 300 Mbit rate, 4ms worth of bandwidth = ~150KB.

**If `burst < ~125KB`, HTB will not let TCP ramp** because each timer wakeup only releases a tiny amount of data. TCP's BDP (bandwidth-delay product) at 25ms RTT × 300 Mbit = ~940KB — so the receive window can't fill if HTB only releases 1500 bytes per timer tick.

We initially set `burst 1500 cburst 1500` (one MTU). Real upload achieved was 70-100 Mbps despite cap 250.

After raising to `burst 128k cburst 128k`:
- Upload went from **101 → 291 Mbps** with cap 300
- Bufferbloat stayed at **+0ms**

Lesson: **always size HTB burst for at least one full RTT's worth of bandwidth**, not one packet.

## The optimal cap value

We tested cap = 200, 250, 300, 350, 500, 700, 900:

| Cap (Mbit) | Download | Upload | DL lat | UL lat | Notes |
|---|---|---|---|---|---|
| 160 | 365 | 45 | +0 | +0 | Over-shaping, waste of bandwidth |
| 200 | 367 | 71 | +20 | +0 | Better |
| 250 | 869 | 229 | +13 | +0 | Good |
| **300** | **931** | **291** | **+5** | **+0** | **Best balance** |
| 350 | 666 | 336 | +23 | +0 | More upload, but ACK starvation kills download |
| 500 | 250 | 229 | +29 | +91 | Cap > ISP real → queue at ISP, bufferbloat returns |
| 900 | varies | varies | high | high | Cap meaningless above ISP capacity |

**Why 350 hurts**: more upload bandwidth used → more ACKs from inbound flows compete for upload queue → download TCP starves waiting for ACKs. This is the classic "ACK starvation". Cake has an `ack-filter` for this; fq_codel doesn't.

**Why 500+ hurts**: when cap > actual ISP delivery, no queue forms at the router, but a queue still forms at the ISP edge — and we have no control over it. Bufferbloat returns.

**The sweet spot is ~95-105% of measured single-stream upload**. Below: wasted capacity. Above: ISP-side queueing.

## Asuswrt daemons stealing CPU

Asuswrt ships with several always-running daemons that interfere with packet processing:

- `conn_diag` — periodically scans all conntrack entries
- `networkmap` — pings LAN clients to discover them
- `aaews` — AiCloud telemetry
- `protect_srv` — AiProtection signature engine
- `bwdpi_*` — TrendMicro DPI for Adaptive QoS classification

Killing/disabling these freed ~50 Mbps of headroom on similar Broadcom hardware (documented on SNBForums). On our V2 we disabled via nvram and `killall`.

## Why this can't reach a full 1Gbps + perfect bufferbloat

Hard ceiling = Broadcom CPU. Without HW offload, the kernel network stack tops out before saturating 1Gbps both directions with active SQM. Best we can do is:

- **931 Mbps down (unshaped, HW path)** — limited by single-flow TCP behavior + waveform server, not router
- **~291 Mbps up (HTB shaped)** — limited by CPU shaping rate
- **A grade bufferbloat** — A+ requires ingress shaping which would halve download throughput

The only way to surpass this on this exact hardware: gnuton fixes Cake compilation, then Cake's ACK filter + diffserv classes might give us another ~10% upload throughput. But hardware ceiling stays.

To break the ceiling: different router. MediaTek MT7986/Filogic 830 (Flint 2, etc.) has open drivers, multi-queue NIC, and Cake support — sustains SQM near line rate. Not the goal here though; this doc is about extracting maximum from V2.
