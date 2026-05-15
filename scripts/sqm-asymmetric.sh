#!/bin/sh
# Asymmetric SQM tuned: shape ONLY upload egress
# fq_codel: quantum 8000, target 8ms, no ECN (drop only)
# Download stays unshaped

WAN=eth0
UPLINK=300

# Persistent HW offload disable
nvram set fc_disable=1
nvram set fc_disable_force=1
fc disable 2>/dev/null
fc config --hw-accel 0 2>/dev/null
nvram unset fc_disable_force
nvram commit

echo 1 > /proc/sys/net/ipv4/tcp_ecn 2>/dev/null

# RPS: spread RX packet processing across all 4 cores (huge win on this hw)
echo f > /sys/class/net/eth0/queues/rx-0/rps_cpus 2>/dev/null
echo 32768 > /sys/class/net/eth0/queues/rx-0/rps_flow_cnt 2>/dev/null
echo 32768 > /proc/sys/net/core/rps_sock_flow_entries 2>/dev/null
for dev in br0 ifb0; do
    for q in /sys/class/net/$dev/queues/rx-*/rps_cpus; do
        echo f > $q 2>/dev/null
    done
done

# Tear down
tc qdisc del dev $WAN root 2>/dev/null
tc qdisc del dev $WAN ingress 2>/dev/null
tc qdisc del dev ifb0 root 2>/dev/null
ip link set ifb0 down 2>/dev/null

# Disable TSO/GSO on WAN
ethtool -K $WAN tso off gso off gro off 2>/dev/null

# EGRESS ONLY: HTB + tuned fq_codel
tc qdisc add dev $WAN root handle 1: htb default 10
tc class add dev $WAN parent 1: classid 1:1 htb rate ${UPLINK}mbit ceil ${UPLINK}mbit
tc class add dev $WAN parent 1:1 classid 1:10 htb rate ${UPLINK}mbit ceil ${UPLINK}mbit burst 128k cburst 128k prio 0 quantum 1514
tc qdisc add dev $WAN parent 1:10 handle 110: fq_codel limit 10240 target 8ms interval 100ms quantum 8000 noecn

echo "$(date) SQM asymmetric tuned: ${UPLINK}up egress, q8000 t8ms noecn, no download shape" >> /tmp/sqm.log
