#!/bin/bash
# socksample.sh <host> <samples> <t_launch_epoch> <outfile>: every 5 s, the SUT :5070 socket's queued bytes and drops
H=$1; N=$2; T=$3; OUT=$4
for i in $(seq 1 $N); do
  sleep 5
  line=$(ssh -o BatchMode=yes -o ConnectTimeout=10 $H 'ss -uanm | grep -A1 ":5070 " | tail -1')
  q=$(echo "$line" | grep -oE 'r[0-9]+,' | tr -d 'r,'); dr=$(echo "$line" | grep -oE 'd[0-9]+' | tr -d 'd')
  echo "t=$(( $(date +%s) - T ))s r${q:-0}, d${dr:-0}" >> $OUT
done
