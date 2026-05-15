#!/bin/sh
# Re-apply SQM if missing (defensive)
if ! tc qdisc show dev eth0 2>/dev/null | grep -q 'htb'; then
    /jffs/scripts/sqm-deploy.sh > /tmp/sqm.log 2>&1
    echo "$(date) SQM re-applied by watchdog" >> /tmp/sqm.log
fi
