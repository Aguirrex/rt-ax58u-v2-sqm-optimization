#!/bin/sh
# Simple bufferbloat verification test (4 parallel streams)

TARGET=1.1.1.1
DURATION=12
PARALLEL=4
DL_URL="https://proof.ovh.net/files/1Gb.dat"
UL_URL="https://speed.cloudflare.com/__up"
RESULTS=/tmp/bbtest-$$
mkdir -p $RESULTS

do_ping() {
    (ping -c $((DURATION * 5)) -W 2 $TARGET 2>/dev/null | grep 'time=' > $RESULTS/$1.txt) &
    echo $!
}

ping_mean() {
    awk -F'time=' '/time=/ {print $2}' $1 | awk '{print $1}' | \
        awk 'BEGIN{s=0;n=0} {s+=$1;n++} END{if(n>0)printf "%.1f", s/n; else print "0"}'
}

ping_p95() {
    awk -F'time=' '/time=/ {print $2}' $1 | awk '{print $1}' | sort -n | \
        awk '{a[NR]=$1} END{if(NR>0){p=int(NR*0.95); if(p<1)p=1; printf "%.1f", a[p]}}'
}

ping_max() {
    awk -F'time=' '/time=/ {print $2}' $1 | awk '{print $1}' | \
        awk 'BEGIN{m=0} {if($1+0>m)m=$1+0} END{printf "%.1f", m}'
}

echo "============================="
echo "  BUFFERBLOAT TEST $(date '+%H:%M:%S')"
echo "============================="

echo "[1/3] Baseline ${DURATION}s..."
PID=$(do_ping "baseline")
wait $PID
BASE=$(ping_mean $RESULTS/baseline.txt)
echo "  Unloaded: ${BASE}ms"

echo ""
echo "[2/3] Download load (${PARALLEL}x for ${DURATION}s)..."
PID=$(do_ping "dl")
i=1; while [ $i -le $PARALLEL ]; do
    curl -sS --max-time $DURATION -o /dev/null "$DL_URL" 2>/dev/null &
    i=$((i+1))
done
wait
wait $PID 2>/dev/null
DL_MEAN=$(ping_mean $RESULTS/dl.txt)
DL_P95=$(ping_p95 $RESULTS/dl.txt)
DL_MAX=$(ping_max $RESULTS/dl.txt)
DL_ADD=$(echo "$DL_MEAN $BASE" | awk '{printf "%.1f", $1-$2}')
echo "  Latency: mean=${DL_MEAN}ms p95=${DL_P95}ms max=${DL_MAX}ms"
echo "  +${DL_ADD}ms over baseline"

echo ""
echo "[3/3] Upload load (${PARALLEL}x for ${DURATION}s)..."
PID=$(do_ping "ul")
i=1; while [ $i -le $PARALLEL ]; do
    dd if=/dev/zero bs=1M count=128 2>/dev/null | \
        curl -sS --max-time $DURATION -o /dev/null \
        -X POST --data-binary @- "$UL_URL" 2>/dev/null &
    i=$((i+1))
done
wait
wait $PID 2>/dev/null
UL_MEAN=$(ping_mean $RESULTS/ul.txt)
UL_P95=$(ping_p95 $RESULTS/ul.txt)
UL_MAX=$(ping_max $RESULTS/ul.txt)
UL_ADD=$(echo "$UL_MEAN $BASE" | awk '{printf "%.1f", $1-$2}')
echo "  Latency: mean=${UL_MEAN}ms p95=${UL_P95}ms max=${UL_MAX}ms"
echo "  +${UL_ADD}ms over baseline"

MAX_ADD=$(echo "$DL_ADD $UL_ADD" | awk '{a=$1+0; b=$2+0; if(a>b)print a; else print b}')
GRADE=$(echo "$MAX_ADD" | awk '{
    n=$1+0;
    if(n<5) print "A+";
    else if(n<30) print "A";
    else if(n<60) print "B";
    else if(n<200) print "C";
    else if(n<400) print "D";
    else print "F"
}')

echo ""
echo "============================="
echo "  GRADE: $GRADE   (+${MAX_ADD}ms worst)"
echo "  Baseline: ${BASE}ms"
echo "  DL load:  +${DL_ADD}ms (p95 ${DL_P95}ms)"
echo "  UL load:  +${UL_ADD}ms (p95 ${UL_P95}ms)"
echo "============================="

rm -rf $RESULTS
