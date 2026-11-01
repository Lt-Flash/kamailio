#!/bin/bash
# tune.sh <apply|restore> <role: sut|farm>
# Records every old value in /tmp/kambench/tune.before on first apply; restore re-applies them and prints the live state.
set -u
MODE=$1; ROLE=$2; D=/tmp/kambench; mkdir -p $D; B=$D/tune.before
NIC=$(ip -4 -o route get 192.0.2.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -1); [ -z "$NIC" ] && NIC=$(ls /sys/class/net | grep -E '^(ens|enp|eth)' | head -1)
NCPU=$(nproc); MASK=$(printf '%x' $(( (1 << NCPU) - 1 )))
SUT_BUF=${SUT_BUF:-8388608}   # server socket buffer bytes (rmem/wmem default+max); clients unchanged
if [ "$ROLE" = sut ]; then RDEF=$SUT_BUF; WDEF=$SUT_BUF; RMAX=$SUT_BUF; WMAX=$(( SUT_BUF > 16777216 ? SUT_BUF : 16777216 )); else RDEF=4194304; WDEF=4194304; RMAX=8388608; WMAX=8388608; fi
KEYS="net.core.rmem_default net.core.wmem_default net.core.rmem_max net.core.wmem_max net.core.netdev_max_backlog net.core.netdev_budget"
case $MODE in
apply)
  if [ ! -f $B ]; then
    { for k in $KEYS; do echo "sysctl $k $(sysctl -n $k)"; done
      echo "txqueuelen $NIC $(cat /sys/class/net/$NIC/tx_queue_len)"
      for q in /sys/class/net/$NIC/queues/rx-*; do echo "rps $q/rps_cpus $(cat $q/rps_cpus)"; done
      [ "$ROLE" = sut ] && echo "qdisc_default $NIC $(tc qdisc show dev $NIC | head -1 | awk '{print $2}')"
    } > $B
  fi
  sysctl -q -w net.core.rmem_max=$RMAX net.core.wmem_max=$WMAX net.core.rmem_default=$RDEF net.core.wmem_default=$WDEF net.core.netdev_max_backlog=10000 net.core.netdev_budget=600
  ip link set dev $NIC txqueuelen 10000
  # RPS only on a single-queue NIC: with hardware multiqueue the NIC already
  # spreads packets, and RPS on top would only re-steer them via IPIs
  if [ $(ls -d /sys/class/net/$NIC/queues/rx-* | wc -l) -le 1 ]; then
    for q in /sys/class/net/$NIC/queues/rx-*; do echo $MASK > $q/rps_cpus; done
  fi
  if [ "$ROLE" = sut ]; then
    ntx=$(ls -d /sys/class/net/$NIC/queues/tx-* | wc -l)
    tc qdisc replace dev $NIC root handle 1: mq 2>/dev/null || true
    for i in $(seq 1 $ntx); do tc qdisc replace dev $NIC parent 1:$(printf %x $i) pfifo_fast; done   # tc class ids are hex
  fi
  ;;
restore)
  [ -f $B ] || { echo "no $B - nothing to restore"; exit 0; }
  while read -r kind a b; do
    case $kind in
      sysctl) sysctl -q -w $a=$b ;;
      txqueuelen) ip link set dev $a txqueuelen $b ;;
      rps) echo $b > $a ;;
      qdisc_default) tc qdisc del dev $a root 2>/dev/null; sleep 0.5 ;;
    esac
  done < $B
  mv $B $B.restored.$(date +%s)
  ;;
esac
echo "$(hostname) $NIC: $(for k in $KEYS; do printf '%s=%s ' ${k#net.core.} $(sysctl -n $k); done)txqueuelen=$(cat /sys/class/net/$NIC/tx_queue_len) rps=$(cat /sys/class/net/$NIC/queues/rx-0/rps_cpus) qdisc=[$(tc qdisc show dev $NIC | awk '{print $2}' | tr '\n' ' ')]"
