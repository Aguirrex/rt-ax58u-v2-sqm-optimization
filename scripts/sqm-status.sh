#!/bin/sh
# SQM status check script

echo "============================="
echo "   SQM STATUS CHECK"
echo "   $(date)"
echo "============================="

echo ""
echo "=== Hardware acceleration ==="
fc status 2>&1 | grep -iE 'HW Acceleration|Flow Ucast|Flow Mcast'
echo ""

echo "=== Offloads (eth0) ==="
ethtool -k eth0 2>&1 | grep -E '^(tcp-segmentation|generic-segmentation|generic-receive):'

echo ""
echo "=== TC qdisc eth0 (upload) ==="
tc -s qdisc show dev eth0 | head -8
echo ""

echo "=== TC qdisc ifb0 (download) ==="
tc -s qdisc show dev ifb0 | head -8
echo ""

echo "=== fq_codel marks (ECN active = working) ==="
echo "Upload (eth0):"
tc -s qdisc show dev eth0 parent 1:10 | grep -E 'maxpacket|ecn_mark|drop_overlimit'
echo "Download (ifb0):"
tc -s qdisc show dev ifb0 parent 1:10 | grep -E 'maxpacket|ecn_mark|drop_overlimit'

echo ""
echo "=== CPU load ==="
uptime
top -b -n 1 | head -3 | grep CPU
