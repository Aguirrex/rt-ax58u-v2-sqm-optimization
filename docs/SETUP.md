# Setup Guide

End-to-end setup on a stock ASUS RT-AX58U V2.

## Prerequisites

- ASUS RT-AX58U **V2** (check label on bottom — must say `H/W ver: A2` or `Ver: 2.x`)
- PC/Mac for SSH access
- About 30 min

## Step 1 — Flash gnuton firmware

Stock ASUS firmware doesn't expose fq_codel/SQM useful primitives, and Asuswrt-Merlin official does **not** support V2 hardware.

1. Download gnuton build for V2 from [releases](https://github.com/gnuton/asuswrt-merlin.ng/releases):
   - File: `RT-AX58U_V2_3004_388.10_2-gnuton1_nand_squashfs.pkgtb`
   - (Or newer stable; check `RT-AX58U_V2_*` in releases)
2. Verify MD5 (file is published with `.md5` sibling)
3. Login router UI → Administration → Firmware Upgrade → upload `.pkgtb`
4. Wait ~5 min, router reboots automatically
5. After reboot, header shows `Asuswrt-Merlin gnuton`

## Step 2 — Enable JFFS scripts

Without this, `/jffs/scripts/*` will not run on boot.

```bash
ssh admin@<router>
nvram set jffs2_scripts=1
nvram commit
```

Or in UI: Administration → System → Enable JFFS custom scripts and configs → Yes → Apply.

## Step 3 — Enable SSH if not already

UI: Administration → System → Enable SSH → LAN only → Apply

## Step 4 — Copy scripts

From your laptop:

```bash
# scp doesn't work on this firmware (no sftp-server), use pipe:
cat scripts/sqm-asymmetric.sh | ssh admin@<router> "cat > /jffs/scripts/sqm-asymmetric.sh"
cat scripts/sqm-deploy.sh     | ssh admin@<router> "cat > /jffs/scripts/sqm-deploy.sh"
cat scripts/sqm-watchdog.sh   | ssh admin@<router> "cat > /jffs/scripts/sqm-watchdog.sh"
cat scripts/sqm-status.sh     | ssh admin@<router> "cat > /jffs/scripts/sqm-status.sh"
cat scripts/services-start    | ssh admin@<router> "cat > /jffs/scripts/services-start"
cat scripts/firewall-start    | ssh admin@<router> "cat > /jffs/scripts/firewall-start"
cat scripts/bufferbloat-test.sh | ssh admin@<router> "cat > /jffs/scripts/bufferbloat-test.sh"

ssh admin@<router> "chmod +x /jffs/scripts/*"
```

## Step 5 — Disable bandwidth-heavy daemons (~+50 Mbps headroom)

```bash
ssh admin@<router>
nvram set bwdpi_db_en=0
nvram set bwdpi_app_en=0
nvram set bwdpi_alive=0
nvram set wrs_protect_enable=0
nvram set wrs_app_enable=0
nvram set wrs_cc_enable=0
nvram set wrs_vp_enable=0
nvram set wrs_mals_enable=0
nvram set TM_EULA=0
nvram set conn_diag=0
nvram set fb_state=0
nvram commit
killall conn_diag networkmap protect_srv 2>/dev/null
```

## Step 6 — Tune `UPLINK` cap for your ISP

The script ships with `UPLINK=300`. This is the upload bandwidth cap in Mbit.

**Measure your real ISP upload first**:

```bash
ssh admin@<router>
# Disable SQM temporarily
tc qdisc del dev eth0 root 2>/dev/null
# Single stream test
dd if=/dev/zero bs=1M count=200 2>/dev/null | curl -sS --max-time 10 -o /dev/null -w '%{speed_upload}\n' -X POST --data-binary @- 'https://speed.cloudflare.com/__up' | awk '{printf "%.0f Mbps\n", $1*8/1000000}'
```

Set `UPLINK` to ~95% of this number:

```bash
sed -i "s/UPLINK=300/UPLINK=<YOUR_NUMBER>/" /jffs/scripts/sqm-asymmetric.sh
```

## Step 7 — Apply SQM

```bash
/jffs/scripts/sqm-deploy.sh
```

## Step 8 — Add cron watchdog

```bash
cru a sqm_watchdog '*/2 * * * * /jffs/scripts/sqm-watchdog.sh'
cru l    # verify
```

(Watchdog reapplies SQM if it falls due to UI activity or service restart.)

## Step 9 — Verify

```bash
/jffs/scripts/sqm-status.sh
```

Expected output snippets:
- `HW Acceleration <Disabled>`
- `qdisc htb 1: root ...` on eth0
- `qdisc fq_codel 110: ... quantum 8000 target 8ms ...`
- `tcp-segmentation-offload: off`

## Step 10 — Test bufferbloat

From your PC: https://www.waveform.com/tools/bufferbloat

Expected:
- Grade: **A** (asymmetric won't give A+ on download since download is unshaped, but real-life impact is what matters)
- Upload latency add: **+0ms** ← the key metric
- Download latency add: +5 to +15ms (depending on test variance)

## Reboot test

```bash
ssh admin@<router> "reboot"
# wait 90 seconds, then:
ssh admin@<router> "/jffs/scripts/sqm-status.sh"
```

Should still show SQM active. If not, check `nvram get jffs2_scripts` returned `1`.

## Done

If grade A and `+0ms` upload, you've replicated this setup.
