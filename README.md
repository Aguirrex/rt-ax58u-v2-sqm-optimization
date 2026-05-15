# RT-AX58U V2 SQM Optimization (gnuton Asuswrt-Merlin)

Achieving **931/291 Mbps with Bufferbloat Grade A** on the ASUS RT-AX58U V2 (BCM6756) running gnuton-fork Asuswrt-Merlin, on a 1 Gbps symmetric ISP plan (Claro Colombia).

## TL;DR Results

| Metric | Before (no SQM, stock) | After (this setup) |
|---|---|---|
| Bufferbloat grade | **F** | **A** |
| Download speed | 880 Mbps | **931 Mbps** |
| Upload speed | 170 Mbps | **291 Mbps** |
| Upload latency under load | **+809ms** | **+0ms** |
| Download latency under load | +9ms | +5ms |

## The problem

- ASUS RT-AX58U V2 uses Broadcom BCM6756 + closed Archer/Runner hardware acceleration
- Standard tc-based SQM (HTB + fq_codel) **bypasses tc** when Archer is active → cap not enforced
- Cake QoS option in gnuton UI is **broken** (kernel module not compiled, see [gnuton commit 2f94dc0](https://github.com/gnuton/asuswrt-merlin.ng/commit/2f94dc0de5e1c2cab61ca6935a0ae5f0c528001c) accidentally disabled `CONFIG_NET_SCH_CAKE`)
- Software-only SQM on this CPU normally caps throughput at ~250-300 Mbps
- 3 of 4 CPU cores saturate at 100% with naive tc setup

## The breakthroughs

Five compounding wins, in order of impact:

1. **Asymmetric shaping** (egress only, leave download unshaped) — frees CPU significantly
2. **RPS (Receive Packet Steering)** spreading RX softirq across all 4 cores — biggest single win
3. **HTB `burst 128k`** instead of default 1500 bytes — TCP can ramp properly
4. **Disable HW offload aggressively** (`fc_disable=1`, `runner_disable=1`, `_force` variants)
5. **Kill ISP-provided daemons** (`conn_diag`, `networkmap`, `protect_srv`) — frees ~50 Mbps headroom

## Files

```
scripts/
├── sqm-asymmetric.sh   ← Main SQM deploy: HTB+fq_codel egress, RPS, HW offload off
├── sqm-deploy.sh       ← Wrapper (calls asymmetric)
├── sqm-watchdog.sh     ← Cron job re-applies if SQM falls
├── sqm-status.sh       ← Quick diagnostic
├── services-start      ← Boot hook → runs sqm-deploy + adds cron
├── firewall-start      ← Re-apply after firewall restart
└── bufferbloat-test.sh ← Local bufferbloat test from router

docs/
├── SETUP.md            ← Step-by-step from stock firmware
├── HOW_IT_WORKS.md     ← Technical deep dive
├── RESEARCH.md         ← Forum/community findings (Broadcom limits, etc.)
└── TROUBLESHOOTING.md  ← Common issues encountered
```

## Quick start (if you have V2 + gnuton + SSH)

```bash
# Copy scripts to /jffs/scripts/
scp scripts/* admin@router:/jffs/scripts/
ssh admin@router
chmod +x /jffs/scripts/*
nvram set jffs2_scripts=1
nvram commit

# Apply immediately
/jffs/scripts/sqm-asymmetric.sh

# Verify
/jffs/scripts/sqm-status.sh
```

## Configuration knobs

In `scripts/sqm-asymmetric.sh`:
- `UPLINK=300` — upload cap in Mbit (tune to ~95% of measured ISP single-stream upload)

## Hardware

- **Router**: ASUS RT-AX58U V2 (BCM6756, ARMv7 quad-core 1.7GHz, 512MB RAM)
- **Firmware**: gnuton Asuswrt-Merlin 3004.388.10_2-gnuton1
- **ISP**: Claro Colombia, GPON 1Gbps symmetric, Skyworth GN630V ONT (double NAT, bridge mode pending technician visit)

## Credits

- Multi-agent research on SQM alternatives, gnuton/Broadcom internals
- Community insights from SNBForums, OpenWrt forum, gnuton GitHub issues
- Specifically helpful: gnuton issue [#615](https://github.com/gnuton/asuswrt-merlin.ng/issues/615), [#932](https://github.com/gnuton/asuswrt-merlin.ng/issues/932)
