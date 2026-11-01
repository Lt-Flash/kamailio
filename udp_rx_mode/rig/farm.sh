#!/bin/bash
# farm.sh <cmd> ...   (runs on each farm host; sipp at sipp)
#   launch <local_ip> <sut host:port> <n> <per_rate> <per_calls> <tag> <portbase>   n sipp UACs in background
#   wait <tag> <timeout_s>        poll until no sipp process is left (exact comm match), kill -9 the rest
#   sum <tag>                     sum the last CSV row of every instance: created ok failed retrans maxretransfail
#   kill                          kill every sipp on this host (exact comm match)
set -u
D=/tmp/kambench; mkdir -p $D
case "$1" in
launch)
  IP=$2; SUT=$3; N=$4; R=$5; C=$6; TAG=$7; PB=$8
  rm -f $D/rf_${TAG}_*.csv $D/rf_${TAG}_*.log
  # launches spread over STAGGER seconds (default 1) so the instances' one-second
  # rate periods do not line up into one burst per second (STAGGER=0: all at once)
  dly=$(awk -v s=${STAGGER:-1} -v n=$N 'BEGIN { printf "%.4f", (n > 0) ? s / n : 0 }')
  for i in $(seq 1 $N); do
    sipp -sf /tmp/kambench/inv486.xml $SUT -i $IP -p $((PB + i)) -mp $((30000 + i * 4)) -r $R -rp 1000 -l 50000 -m $C -timeout 150s -nostdin -buff_size 4194304 -trace_stat -stf $D/rf_${TAG}_${i}.csv -fd 5 -bg > $D/rf_${TAG}_${i}.log 2>&1
    sleep $dly
  done
  sleep 1; echo "$(hostname -s): launched $N x $R cps (=$((N*R))) x $C calls, sipp procs now $(pgrep -cx sipp)"
  ;;
launchtcp)
  # like launch, over TCP: t1 = one connection per instance, tn = one per call
  IP=$2; SUT=$3; N=$4; R=$5; C=$6; TAG=$7; PB=$8; TR=${9:-t1}
  rm -f $D/rf_${TAG}_*.csv $D/rf_${TAG}_*.log
  for i in $(seq 1 $N); do
    sipp -sf /tmp/kambench/inv486.xml $SUT -t $TR -i $IP -p $((PB + i)) -r $R -rp 1000 -l 50000 -m $C -timeout 150s -nostdin -buff_size 4194304 -trace_stat -stf $D/rf_${TAG}_${i}.csv -fd 5 -bg > $D/rf_${TAG}_${i}.log 2>&1
  done
  sleep 1; echo "$(hostname -s): launched $N x $R cps (=$((N*R))) x $C calls over tcp $TR, sipp procs now $(pgrep -cx sipp)"
  ;;
launchreg)
  IP=$2; SUT=$3; N=$4; R=$5; C=$6; TAG=$7; PB=$8; H=$(hostname -s)
  rm -rf $D/reg_${TAG}_*; 
  for i in $(seq 1 $N); do
    mkdir -p $D/reg_${TAG}_$i; ( cd $D/reg_${TAG}_$i && sipp -sf register_noauth.xml $SUT -i $IP -s "${H}p${i}" -p $((PB + i)) -r $R -rp 1000 -l 50000 -m $C -timeout 150s -nostdin -buff_size 4194304 -trace_rtt -rtt_freq 1 -trace_stat -stf $D/rf_${TAG}_${i}.csv -fd 5 -bg > $D/rf_${TAG}_${i}.log 2>&1 )
  done
  sleep 1; echo "$H: launched $N x $R REGISTER/s (=$((N*R))) x $C, sipp procs now $(pgrep -cx sipp)"
  ;;
rtthist)
  TAG=$2
  cat $D/reg_${TAG}_*/*_rtt.csv 2>/dev/null | awk -F';' 'NR>0 && $2 ~ /^[0-9.]+$/ {h[int($2)]++} END {for (k in h) printf "%d:%d\n", k, h[k]}'
  ;;
wait)
  TAG=$2; T=$3; for s in $(seq 1 $T); do [ "$(pgrep -cx sipp)" = 0 ] && break; sleep 1; done
  left=$(pgrep -cx sipp); for p in $(pgrep -x sipp); do kill -KILL $p 2>/dev/null; done
  echo "$(hostname -s): farm done after ${s}s, killed=$left"
  ;;
sum)
  TAG=$2
  python3 - $D $TAG <<'PY'
import sys,glob
D,TAG=sys.argv[1],sys.argv[2]; tot={"TotalCallCreated":0,"SuccessfulCall(C)":0,"FailedCall(C)":0,"Retransmissions(C)":0,"FailedMaxUDPRetrans(C)":0,"FailedTcpConnect(C)":0,"FailedTcpClosed(C)":0}; n=0
for f in glob.glob("%s/rf_%s_*.csv"%(D,TAG)):
    lines=[l for l in open(f) if l.strip()]
    if len(lines)<2: continue
    h=lines[0].strip().split(";"); v=lines[-1].strip().split(";"); n+=1
    for k in tot:
        if k in h:
            try: tot[k]+=int(v[h.index(k)])
            except: pass
print("instances=%d created=%d ok=%d failed=%d retrans=%d maxretrans_fail=%d tcp_connect_fail=%d tcp_closed=%d" % (n,tot["TotalCallCreated"],tot["SuccessfulCall(C)"],tot["FailedCall(C)"],tot["Retransmissions(C)"],tot["FailedMaxUDPRetrans(C)"],tot["FailedTcpConnect(C)"],tot["FailedTcpClosed(C)"]))
PY
  ;;
kill) for p in $(pgrep -x sipp); do kill -KILL $p 2>/dev/null; done; echo "$(hostname -s): sipp left $(pgrep -cx sipp)" ;;
esac
