#!/bin/bash
# kamsut.sh <cmd> [args]   (runs on the SUT; files in /tmp/kambench)
#   start <tag> <kamailio args...>  start kamailio in the background, wait for the socket, print pids and cmdline
#   pids                            pids of comm kamailio whose cmdline carries -f $CFG
#   ticks                           utime+stime ticks summed over those pids, plus epoch.ms
#   sock                            the :5070 socket's live buffer sizes
#   nstat                           UDP error counters
#   rpc <cmd...>                    kamcmd over the ctl socket
#   perfcpu <tag> <secs>            record system-wide cpu-clock (time-based), 999 Hz, no call graph
#   perfstat <tag> <secs>           futex / sched_yield syscalls and context switches over the kamailio pids
#   perfcg <tag> <secs>             record cpu-clock dwarf call graphs at 499 Hz on the kamailio pids (shm/pkg split)
#   perffx <tag> <secs>             record every futex syscall with a 2 KB dwarf stack (who calls it); keep <secs> short
#   perfpost <tag>                  after the load: turn the three recordings into text, delete the data
#   backing                         huge pages per process and on the host
#   stop                            TERM then KILL by tracked pid; verify none left
set -u
D=/tmp/kambench; mkdir -p $D
# perf data and its text on disk: /tmp is tmpfs (RAM) on this host
V=/var/tmp/kambench; mkdir -p $V
# the build under test and its config (mpath must match the build)
PREFIX=${PREFIX:-/opt/kamailio-stock}
CFG=${CFG:-$D/kam.cfg}
pids_of(){ for p in /proc/[0-9]*; do [ "$(cat $p/comm 2>/dev/null)" = kamailio ] || continue; tr '\0' ' ' < $p/cmdline 2>/dev/null | grep -q -- "-f $CFG " && basename $p; done; }
pidlist(){ pids_of | tr '\n' ',' | sed 's/,$//'; }
case "$1" in
start)
  TAG=$2; shift 2
  rm -f $D/kamailio_ctl
  setsid nohup $PREFIX/sbin/kamailio -f $CFG -DD -E "$@" > $D/start-$TAG.log 2>&1 < /dev/null &
  # wait for the whole family: the workers of the config plus the five others (main, timers, ctl)
  ch=$(/bin/grep -oE '^children=[0-9]+' $CFG | head -1 | cut -d= -f2); want=$(( ${ch:-8} + 5 ))
  for i in $(seq 1 100); do sleep 0.2; n=$(pids_of | wc -l); ss -ulnH 2>/dev/null | grep -q ":5070 " && [ $n -ge $want ] && break; done
  sleep 1; P=$(pids_of | tr '\n' ' '); n=$(echo $P | wc -w)
  set=" $P "; main=""; for p in $P; do pp=$(awk '{print $4}' /proc/$p/stat 2>/dev/null); case "$set" in *" $pp "*) ;; *) main=$p;; esac; done
  echo "procs=$n main=$main"
  echo "cmdline: $(tr '\0' ' ' < /proc/$main/cmdline)"
  /bin/grep -E 'ERROR|CRITICAL|memory manager' $D/start-$TAG.log | head -6 | cut -c1-200
  ;;
pids)  pids_of | tr '\n' ' '; echo ;;
ticks)
  t=0; for p in $(pids_of); do t=$(( t + $(awk '{print $14+$15}' /proc/$p/stat 2>/dev/null || echo 0) )); done
  echo "$t $(date +%s.%N | cut -c1-14)"
  ;;
ctxsw)
  # context switches (voluntary + involuntary) of every kamailio process, summed
  c=0; for p in $(pids_of); do c=$(( c + $(awk '/ctxt_switches/ {s+=$2} END {print s+0}' /proc/$p/status 2>/dev/null) )); done
  echo $c
  ;;
sock)  ss -uanm | /bin/grep -A1 ":5070 " | tail -1 | grep -oE 'rb[0-9]+|tb[0-9]+' | tr '\n' ' '; echo ;;
nstat) nstat -az UdpRcvbufErrors UdpSndbufErrors UdpInErrors UdpInDatagrams UdpOutDatagrams | awk '{print $1"="$2}' | tr '\n' ' '; echo ;;
rpc)   shift; $PREFIX/sbin/kamcmd -s unix:$D/kamailio_ctl "$@" ;;
perfcpu)
  TAG=$2; S=$3
  perf record -q -e cpu-clock -F 999 -a -o $V/$TAG.cpu.data -- sleep $S > /dev/null 2>&1
  echo "perfcpu $TAG: $(stat -c %s $V/$TAG.cpu.data) bytes"
  ;;
perfstat)
  TAG=$2; S=$3
  perf stat -x, -e syscalls:sys_enter_futex,syscalls:sys_enter_sched_yield,context-switches,task-clock -p $(pidlist) -- sleep $S 2> $V/$TAG.stat.txt > /dev/null
  echo "perfstat $TAG: $(tr '\n' ' ' < $V/$TAG.stat.txt)"
  ;;
perfcg)
  TAG=$2; S=$3
  perf record -q -e cpu-clock -F 499 --call-graph dwarf,8192 -p $(pidlist) -o $V/$TAG.cg.data -- sleep $S > /dev/null 2>&1
  echo "perfcg $TAG: $(stat -c %s $V/$TAG.cg.data) bytes"
  ;;
perffx)
  TAG=$2; S=$3
  perf record -q -e syscalls:sys_enter_futex --call-graph dwarf,2048 -p $(pidlist) -o $V/$TAG.fx.data -- sleep $S > /dev/null 2>&1
  echo "perffx $TAG: $(stat -c %s $V/$TAG.fx.data) bytes"
  ;;
perfpost)
  # after the load: symbolise while the binary and modules are still the
  # ones recorded, then drop the raw data
  TAG=$2
  perf report -i $V/$TAG.cpu.data --sort comm,dso,sym -F sample,comm,dso,sym --stdio -q 2>/dev/null > $V/$TAG.cpu.txt
  perf script -i $V/$TAG.cg.data -F comm,ip,sym 2>/dev/null > $V/$TAG.cg.txt
  perf script -i $V/$TAG.fx.data -F comm,ip,sym 2>/dev/null > $V/$TAG.fx.txt
  rm -f $V/$TAG.cpu.data $V/$TAG.cg.data $V/$TAG.fx.data
  echo "perfpost $TAG: cpu $(wc -l < $V/$TAG.cpu.txt) rows, cg $(wc -l < $V/$TAG.cg.txt) lines, fx $(wc -l < $V/$TAG.fx.txt) lines"
  ;;
wcpu)
  # <secs>: CPU ticks over <secs> of each process that receives or handles
  # udp (pids and descriptions from core.psx): "child=N" the forked udp
  # workers, "rx=N" a udp_receiver_mode receiver process, "async=N" its
  # async task workers; one line "<label> ticks=T" each
  secs=${2:-10}
  $PREFIX/sbin/kamcmd -s unix:$D/kamailio_ctl core.psx | tr -s ' \t\n' ' ' | grep -oE 'PID: [0-9]+ DSC: [^{}]*' | awk '
    /DSC: udp receiver child=/ { match($0, /child=[0-9]+/); print $2, substr($0, RSTART, RLENGTH); next }
    /DSC: udp multithreaded receiver/ { print $2, "rx=" r++; next }
    /DSC: Async Task Worker/ { print $2, "async=" a++; next }' > /tmp/kambench/wpids.txt
  declare -A T0
  while read -r p c; do T0[$p]=$(awk '{print $14+$15}' /proc/$p/stat 2>/dev/null); done < /tmp/kambench/wpids.txt
  sleep $secs
  while read -r p c; do t1=$(awk '{print $14+$15}' /proc/$p/stat 2>/dev/null); echo "$c ticks=$(( ${t1:-0} - ${T0[$p]:-0} ))"; done < /tmp/kambench/wpids.txt
  ;;
dlg)
  # the dialog module's active count, one line
  $PREFIX/sbin/kamcmd -s unix:$D/kamailio_ctl dlg.stats_active 2>&1 | tr -s ' \t\n' ' '; echo
  ;;
sockets)
  # the listener's sockets: count and inodes (one per worker in auto/hash)
  ss -ulnHe "sport = :5070" | grep -oE 'ino:[0-9]+' | sort | uniq | wc -l
  ;;
mem)
  # one line: the group's resident memory from /proc (Pss counts a shared page
  # once across the group), the host's Shmem, the manager's own shm figures
  # and the pkg figures summed over the processes
  R=0; P=0; N=0
  for p in $(pids_of); do
    set -- $(awk '/^Rss:/ {r=$2} /^Pss:/ {s=$2} END {print r+0, s+0}' /proc/$p/smaps_rollup 2>/dev/null)
    R=$((R + ${1:-0})); P=$((P + ${2:-0})); N=$((N + 1))
  done
  sh=$(awk '/^Shmem:/ {print $2}' /proc/meminfo)
  m=$($PREFIX/sbin/kamcmd -s unix:$D/kamailio_ctl core.shmmem 2>/dev/null | tr -s ' \t\n' ' ' | grep -oE '(real_used|max_used|used|free|fragments): [0-9]+' | tr -d ' ' | tr ':' '=' | tr '\n' ' ')
  pk=$($PREFIX/sbin/kamcmd -s unix:$D/kamailio_ctl pkg.stats 2>/dev/null | tr -s ' \t\n' ' ' | grep -oE '(real_used|used): [0-9]+' | awk '{if ($1=="used:") u+=$2; else r+=$2} END {printf "used=%d real_used=%d", u, r}')
  echo "procs=$N rss_kb=$R pss_kb=$P host_shmem_kb=$sh shm{ $m} pkg{ $pk }"
  ;;
backing)
  # what the run got: huge pages per process (main, one UDP worker, the timer)
  # and on the host
  for p in $(pids_of); do
    printf 'pid=%s ' $p
    awk '/^(Rss|AnonHugePages|ShmemPmdMapped|Shared_Hugetlb|Private_Hugetlb):/ {printf "%s=%s ", $1, $2}' /proc/$p/smaps_rollup
    echo
  done | head -4
  awk '/^(AnonHugePages|ShmemHugePages|HugePages_Total|HugePages_Free|Hugetlb):/ {printf "%s=%s ", $1, $2} END {print ""}' /proc/meminfo
  ;;
stop)
  P=$(pids_of); for p in $P; do kill -TERM $p 2>/dev/null; done
  for i in $(seq 1 75); do sleep 0.2; [ -z "$(pids_of)" ] && break; done
  for p in $(pids_of); do kill -KILL $p 2>/dev/null; done; sleep 0.5
  echo "left=$(pids_of | wc -l) port5070=$(ss -ulnH | grep -c ':5070 ')"
  ;;
esac
