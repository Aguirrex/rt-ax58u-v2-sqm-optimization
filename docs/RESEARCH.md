# Research findings

Notable community/upstream evidence gathered while solving this. Useful to remember why we made specific choices.

## The Cake-not-compiled bug

In May 2025, gnuton commit `2f94dc0` ("updated config base") accidentally flipped `CONFIG_NET_SCH_CAKE=y` → `# CONFIG_NET_SCH_CAKE is not set` in the V1 (BCM6750) and V2 (BCM6756) kernel configs.

- Diff: https://github.com/gnuton/asuswrt-merlin.ng/commit/2f94dc0de5e1c2cab61ca6935a0ae5f0c528001c
- Reported in [SNBForums "RT-AX58U_v2 CAKE_QoS_Not_Working"](https://www.snbforums.com/threads/rt-ax58u_v2-cake_qos_not_working.95945/) (Oct 2025)
- Also tracked in [gnuton issue #615](https://github.com/gnuton/asuswrt-merlin.ng/issues/615)
- gnuton did add `CONFIG_NET_CLS_MATCHALL=y` in Jul 2025 (prep work), but **never re-enabled the Cake flag**

As of May 2026, latest gnuton master still has Cake disabled.

UI still exposes "Cake" option. Selecting it silently fails — kernel rejects qdisc, falls back to `pfifo_fast`.

## RMerlin's hard ceiling statement

[SNBForums, Sep 2025](https://www.snbforums.com/threads/throughput-bandwidth-of-asuswrt-merlin-supported-routers.95723/), post #14:

> "Without FC/Runner, none of these Broadcom routers will get over ~450 Mbps. Anything higher will require at least FC. And I believe that beyond ~1 Gbps you typically also need Runner."

This is from the firmware author himself. BCM6756 is weaker than the BCM4908/BCM4912 used in AX86U/AX88U, so the realistic ceiling on RT-AX58U V2 is lower — 250-300 Mbps for full bidirectional shaping.

## CakeQOS bidirectional vs egress-only benchmark

[SNBForums CakeQOS thread, page 15](https://www.snbforums.com/threads/cakeqos-merlin.64800/page-15):

Same Broadcom router (4908-class), Flow Cache/Runner disabled:
- No QoS: 560 Mbps
- CAKE egress only: 400 Mbps
- CAKE bidirectional: 300 Mbps

**Egress-only saves ~33% throughput vs bidirectional**. Directly motivated our choice of asymmetric setup.

## AiProtection / bwdpi CPU impact

[SNBForums CakeQOS thread, page 60](https://www.snbforums.com/threads/cakeqos-merlin.64800/page-60):

> "WHEN I disable AiProtection, memory settles down to 60% and CPU 1-2%... and everything was OK."

Multiple users reported 50+ Mbps throughput improvement on AC86U just by disabling AiProtection/bwdpi.

## FlexQoS + Flow Cache hybrid path

[SNBForums "QoS on 1Gbps network speeds" thread, page 3](https://www.snbforums.com/threads/qos-on-1gbps-network-speeds.73963/page-3):

User on RT-AX86U (BCM4908, much stronger than V2):
- Adaptive QoS at 940/28 Mbps + FlexQoS + AiProtection disabled = **920/470 Mbps measured**

Why this is faster than CakeQOS: Adaptive QoS keeps Flow Cache enabled (hybrid HW path), where CakeQOS forces all HW offload off.

We didn't go this route because:
1. V2 is weaker than the AX86U in that test
2. Adaptive QoS uses Trend Micro DPI, which is heavy itself
3. Our solution works without depending on FlexQoS userspace scripts

But it's an alternative path worth knowing exists.

## HTB vs Cake CPU comparison (Lucid benchmark)

[Lucid blog, Nov 2023](https://blog.lucid.net.au/2023/11/19/linux-tc-htb-cake-sfq-and-codel-performance-comparison/):

On a 1Gbps fibre link, HTB+CoDel and HTB+SFQ use significantly less kernel `sy` CPU than Cake at the same line rate, with comparable bufferbloat scores.

Motivates HTB+fq_codel over Cake even when Cake is available — Cake adds diffserv tins, ACK filter, dual-isohost machinery that costs CPU per packet.

## OpenWrt IRQ affinity guidance

[OpenWrt forum, Jan 2025](https://forum.openwrt.org/t/irqbalance-and-sqm/245295):

Marked solution: **do not use irqbalance with SQM**. Instead, manually pin via `/proc/irq/*/smp_affinity`. Keep WAN/WiFi IRQs off CPU0 (dedicate it to routing/tc); spread to CPUs 1-3.

For Broadcom Merlin specifically, RMerlin says Asus/Broadcom already do affinity tuning at boot. We didn't override IRQ affinity — RPS alone gave us the parallelization we needed.

## eBPF queueing not viable on kernel 4.19

eBPF as a tc *qdisc* (`bpf_qdisc_ops`) landed only in Linux 6.13 (Jan 2025). Our gnuton kernel is 4.19. No backport exists for ARMv7.

eBPF as tc *classifier/action* is available, but doesn't help with AQM/scheduling — only filtering/redirect.

## Cake-mq (multi-core Cake) not portable

[OpenWrt forum cake-mq thread](https://forum.openwrt.org/t/cake-mq-backport-of-multi-core-capable-cake-implementation-to-25-12-branch/246349):

Multi-core Cake (which would help solve the qdisc-lock bottleneck) requires:
- Modern kernel (6.x)
- Multi-queue NIC driver

BCM6756 has neither: kernel is 4.19, Ethernet driver is single-queue closed Broadcom. Not portable.

## gnuton attitude toward QoS

[SNBForums, dave14305, Oct 2025](https://www.snbforums.com/threads/rt-ax58u_v2-cake_qos_not_working.95945/page-2):

> "Gnuton, despite his brave effort to provide firmware for additional models, does not seem to care much about QoS (perhaps he doesn't need it with his connection). It's been a chronic complaint on his Github and takes months to get his attention."

Don't expect upstream fixes for V2 QoS issues quickly. Reasonable to invest time in our own scripted workaround.

## Bandwidth Monitor UI page disables QoS

[SNBForums Cake-disabled thread, Tony132's post](https://www.snbforums.com/threads/cake-is-disabled-even-though-it-is-selected.93419/):

> "Look in your system log for any entries about bwdpi. I suspect when you navigate to the Adaptive QoS tab, the Bandwidth Monitor page opens and restarts the firewall or qos if Trend Micro is not enabled."

Practical takeaway: **avoid the Bandwidth Monitor / Adaptive QoS pages in the gnuton UI** once your scripted SQM is running. Browsing those pages can silently reset qdiscs. The cron watchdog catches this within 2 min.

## OpenWrt asymmetric shaping recommendation

[OpenWrt SQM guide](https://openwrt.org/docs/guide-user/network/traffic-shaping/sqm-details):

For asymmetric connections (typical residential), shape only upload when CPU is constrained. Documented multiple places, e.g. [r/HomeNetworking PSA](https://www.reddit.com/r/HomeNetworking/comments/fvhr4w/psa_sqm_cake_nat_and_bufferbloat_tuning/).

Even though our plan is "symmetric 1Gbps", in practice Claro Colombia delivers asymmetric in peak hours (download holds up better than upload). Same recommendation applies.

## Hardware reality table

Confirmed throughput data points from various Broadcom routers, all with HW offload disabled:

| Router | Chipset | Throughput with SQM | Source |
|---|---|---|---|
| RT-AX58U V2 (ours) | BCM6756 (ARMv7 4×1.7) | ~300 Mbps bidirectional / 900+ down asymmetric | This project |
| RT-AC86U | BCM4906 (ARMv8 2×1.8) | ~400 Mbps traditional QoS | SNBForums |
| RT-AX86U | BCM4908 (ARMv8 4×1.8) | 920/470 with FlexQoS + Flow Cache hybrid | SNBForums #46 |
| RT-AX88U | BCM4908 (ARMv8 4×1.8) | similar to AX86U | Multiple threads |

**To exceed ~300 Mbps full bidirectional SQM on the V2 specifically, hardware change is the only path.** MediaTek MT7986/Filogic 830 (e.g. GL.iNet Flint 2) sustains SQM near line rate on a 1Gbps connection.
