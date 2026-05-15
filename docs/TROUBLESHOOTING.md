# Troubleshooting

Real issues encountered during this project, with diagnoses and fixes.

## Symptom: Cake selected in UI, but bufferbloat tests still F

**Cause**: gnuton kernel for V2 has `CONFIG_NET_SCH_CAKE` disabled (accidentally, in commit `2f94dc0`, May 2025, still not fixed in master).

**Verify**:
```bash
tc qdisc show dev eth0        # shows pfifo_fast, NOT cake
modprobe sch_cake             # → "module sch_cake not found"
tc qdisc add dev eth0 root cake bandwidth 100mbit   # → "RTNETLINK: No such file or directory"
```

**Fix**: don't use Cake. Use HTB + fq_codel via the included scripts (fq_codel IS compiled into kernel).

---

## Symptom: HTB cap configured but real speed exceeds it

**Cause**: Broadcom Archer/Runner hardware acceleration is bypassing tc.

**Verify**:
```bash
fc status | grep "HW Acceleration"     # if "Enabled", that's the problem
```

**Fix**:
```bash
nvram set fc_disable=1
nvram set fc_disable_force=1
nvram set runner_disable=1
nvram set runner_disable_force=1
fc disable
fc config --hw-accel 0
nvram commit
```

The `_force` variants are essential. Without them, gnuton silently re-enables acceleration after any QoS/firewall service restart.

---

## Symptom: HTB cap configured at high value, actual throughput is half

**Cause**: HTB `burst` is too small. With default `burst 1500` (one MTU), TCP cannot ramp because each Linux timer tick only releases ~1500 bytes.

**Fix**: set burst to ~125KB minimum:
```bash
tc class change dev eth0 parent 1:1 classid 1:10 htb \
  rate 300mbit ceil 300mbit \
  burst 128k cburst 128k \
  prio 0 quantum 1514
```

In our case: upload went 101 → 291 Mbps with this change alone.

---

## Symptom: 3 CPU cores at 100% during throughput test

**Cause**: All RX softirq processing on CPU0; no parallelization.

**Fix**: enable RPS (Receive Packet Steering):
```bash
echo f > /sys/class/net/eth0/queues/rx-0/rps_cpus      # all 4 cores
echo 32768 > /sys/class/net/eth0/queues/rx-0/rps_flow_cnt
echo 32768 > /proc/sys/net/core/rps_sock_flow_entries
# Also on br0 and ifb0 if used
```

Throughput jumped from 367 → 869 Mbps with RPS alone.

---

## Symptom: SQM works after manual setup, but disappears after reboot

**Cause**: `jffs2_scripts=0`. Custom scripts not enabled.

**Fix**:
```bash
nvram set jffs2_scripts=1
nvram commit
```

Then ensure `/jffs/scripts/services-start` exists and is executable.

---

## Symptom: SQM works after manual setup, but disappears mid-day

**Cause**: Asuswrt service restarts (firewall, QoS, NAT change in UI) silently reset qdiscs.

**Fix**: Cron watchdog re-applies every 2 min:
```bash
cru a sqm_watchdog '*/2 * * * * /jffs/scripts/sqm-watchdog.sh'
```

The watchdog script checks if HTB exists on eth0; if not, redeploys.

---

## Symptom: Big maxpacket values (>30KB) shown in `tc -s qdisc show`

**Cause**: TSO/GSO (TCP segmentation offload, generic segmentation offload) is enabled. Big packets reach fq_codel intact, breaking 5ms latency target.

**Fix**:
```bash
ethtool -K eth0 tso off gso off gro off
ethtool -K ifb0 gso off gro off
```

After: `maxpacket` should be 1514 (MTU) or close.

---

## Symptom: SSH disconnects during multi-stream upload test from router

**Cause**: 4-8 parallel HTTPS uploads from router itself maxes ARM CPU (TLS encryption), starving SSH responses.

**Fix**: Test with fewer streams (2-3) from router. For full saturation testing, use waveform.com from a PC client (offloads encryption to the PC).

---

## Symptom: Upload speed test gives wildly different results each run

**Cause**: Multiple compounding sources of variance:
- ISP backend variance (especially in peak hours)
- Test server (waveform/cloudflare/fast) congestion or geographic distance
- WiFi link quality (if not on cable)
- TCP per-flow slow-start with low parallel count

**Diagnose**: test from router itself to isolate. Single curl upload to Cloudflare:
```bash
dd if=/dev/zero bs=1M count=200 2>/dev/null | \
  curl -sS --max-time 10 -o /dev/null -w '%{speed_upload}\n' \
  -X POST --data-binary @- 'https://speed.cloudflare.com/__up' | \
  awk '{printf "%.0f Mbps\n", $1*8/1000000}'
```

If router-side is stable but PC-side varies → WiFi or PC.
If router-side also varies → ISP/server.

---

## Symptom: Download speed dropped after raising upload cap

**Cause**: ACK starvation. Higher upload utilization → ACK packets for inbound flows queue behind upload data → download TCP slows waiting for ACKs.

**Example**: cap 250 → 926/229 Mbps. cap 350 → 666/336 Mbps. Cap 350 actually loses 260 Mbps download for 107 Mbps upload gain.

**Fix**: keep upload cap at ~95-105% of measured ISP single-stream upload. Don't over-provision.

In Cake this is solved by `ack-filter` (separate queue/quantum for ACKs). fq_codel doesn't have it, so we rely on cap sizing.

---

## Symptom: Test from PC over cable is same speed as WiFi

**Cause**: Cable is Cat5 (Fast Ethernet, 100 Mbps cap). The cable can't deliver gigabit regardless of router.

**Verify**:
```bash
ssh admin@router "ethtool eth0 | grep Speed"      # WAN link
# Also check link speed of the LAN port your PC is on (eth1/eth2/eth3)
```

If port says `100Mb/s` instead of `1000Mb/s` → cable problem.

**Fix**: replace with Cat5e or Cat6.

---

## Symptom: `services-start` script not running on boot

**Causes** (in order of likelihood):
1. `jffs2_scripts=0` — see above
2. Script not executable: `chmod +x /jffs/scripts/services-start`
3. Script has Windows line endings: `dos2unix /jffs/scripts/services-start`
4. Script depends on services not yet up; wrap in `(sleep 30; ...) &`

The shipping script already has the sleep + background pattern.

---

## Symptom: `cru l` shows no entries after reboot

**Cause**: Cron entries are stored in nvram-backed memory but ASUS firmware re-initializes cron on certain events.

**Fix**: add `cru a` command to `/jffs/scripts/services-start`. The shipping script does this.

---

## Symptom: "Cake QoS" turning ON in UI disables QoS

**Cause**: gnuton UI thinks Cake exists, tries to apply, kernel silently rejects (no `sch_cake`), falls back to `pfifo_fast`. Your previous Adaptive QoS / Traditional QoS settings are also wiped.

**Fix**: never select Cake in UI. Keep UI QoS = OFF. Use `/jffs/scripts/sqm-asymmetric.sh` instead.

---

## Useful diagnostic commands

```bash
# Full SQM status
/jffs/scripts/sqm-status.sh

# CPU per-core during load
top -b -n 1 | head -3 | grep CPU      # busybox top is limited
cat /proc/loadavg

# Per-core idle (if available)
grep ^cpu /proc/stat                  # delta over time = per-core usage

# Interface stats
ip -s link show eth0

# HTB rate at this instant
tc -s class show dev eth0 classid 1:10 | grep rate

# fq_codel marks/drops
tc -s qdisc show dev eth0 parent 1:10 | grep -E 'maxpacket|ecn_mark|drop_overlimit'

# Active conntrack entries
cat /proc/sys/net/netfilter/nf_conntrack_count

# Free memory
free -k
```
