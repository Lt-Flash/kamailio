#!/bin/bash
# memsample.sh <host> <samples> <interval_s> <t_launch_epoch> <outfile>:
# every <interval> s, the kamailio group's memory on the SUT (kamsut.sh mem,
# PREFIX/CFG from the environment) with the time since the drivers launched
H=$1; N=$2; I=$3; T=$4; OUT=$5
for i in $(seq 1 $N); do
  line=$(timeout 25 ssh -o BatchMode=yes -o ConnectTimeout=10 $H "PREFIX=$PREFIX CFG=$CFG bash /tmp/kambench/kamsut.sh mem" 2>/dev/null)
  echo "t=$(( $(date +%s) - T ))s ${line:-no sample}" >> $OUT
  sleep $I
done
