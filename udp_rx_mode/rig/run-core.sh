#!/bin/bash
# run.sh: profile stock Kamailio in tm mode (INVITE -> 486 by tm, ACK absorbed)
# on the SUT (192.0.2.26), loaded by sipp from the DRIVERS
# (default 222 + 223 + 225; 225 is also the build host: a point never starts
# while it builds). Only the drivers are tuned and touched.
# Tunes the hosts first and restores them in the EXIT trap, whatever happens.
# Per point: CPU over a window with nothing else attached, then perf sampling,
# syscall counts and call graphs in separate later windows of the same load.
set -u
S=${S:-$(cd "$(dirname "$0")" && pwd)}
R=${R:-$S/results}; mkdir -p $R
SUT=${SUT:-192.0.2.26}
# sipp drivers; 222 is this host and runs the farm locally, the others over ssh
DRIVERS=${DRIVERS:-"192.0.2.22 192.0.2.23 192.0.2.25"}; LOCAL=192.0.2.22
RATES=${RATES:-"60000 45000 30000 20000 10000"}; ARMS=${ARMS:-"qm fm"}
LOADS=${LOADS:-85}; PERUAC=${PERUAC:-2000}
SHM=${SHM:-2048}
declare -A FLAGS=( [qm]="-x qm -X qm -m $SHM -M 32" [fm]="-x fm -X fm -m $SHM -M 32" [tlsf]="-x tlsf -X tlsf -m $SHM -M 32" [qmstock]="-x qm -X qm -m $SHM -M 32" [fmstock]="-x fm -X fm -m $SHM -M 32" [fm4k]="-x fm -X fm -m $SHM -M 32" [qm4k]="-x qm -X qm -m $SHM -M 32" [tlsf4k]="-x tlsf -X tlsf -m $SHM -M 32" )
# page backing (pages.sh): per arm, else PAGES for the whole pass, else the host as it is
declare -A APAGES=( [fm4k]=4k [qm4k]=4k [tlsf4k]=4k )
PAGES=${PAGES:-}
# arms that run another build than KPREFIX: the stock one, as a control
declare -A APREFIX=( [qmstock]=/opt/kamailio-stock [fmstock]=/opt/kamailio-stock [fm4k]=${CORE:-/opt/kamailio-udprx} [qm4k]=${CORE:-/opt/kamailio-udprx} [tlsf4k]=${CORE:-/opt/kamailio-udprx} )
# NOPERF=1: the CPU window only, no perf windows (they stall the workers and
# cause retransmissions of their own) and no perf post-processing
NOPERF=${NOPERF:-0}
# the build under test, and a config whose mpath points at its modules
KPREFIX=${KPREFIX:-/opt/kamailio-stock}
KCFG=${KCFG:-/tmp/kambench/kam.cfg}
sshx(){ timeout ${SSHT:-60} ssh -o BatchMode=yes -o ConnectTimeout=10 "$@"; }
TS(){ date '+%F %H:%M:%S'; }; say(){ echo "[$(TS)] $*"; }
ind(){ sed 's/^/    /'; }
# build or test jobs on the SUT: a point never runs next to one
ci_busy(){ sshx $SUT 'n=0; for p in make cc1 cc1plus; do n=$((n + $(pgrep -cx $p))); done; echo $n'; }
onhost(){ local h=$1; shift; if [ "$h" = $LOCAL ]; then bash -c "$*"; else sshx $h "$*"; fi; }
sippn(){ local h; for h in $DRIVERS; do printf '%s:%s ' ${h##*.} "$(onhost $h 'pgrep -cx sipp')"; done; }
# a driver running another test (sipp) or a build: refuse at start, mark the point at its end
drv_busy(){ local h c r=""; for h in $DRIVERS; do c=$(onhost $h 'echo "$(pgrep -cx sipp)/$(pgrep -cx make)/$(pgrep -cx cc1)"'); [ "$c" != 0/0/0 ] && r="$r ${h##*.}:$c"; done; echo "$r"; }

restore(){
  say "cleanup: farm kill, SUT stop, host tuning restore"
  for h in $DRIVERS; do onhost $h "bash /tmp/kambench/farm.sh kill"; done
  sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh stop
  sshx $SUT bash /tmp/kambench/pages.sh restore | ind
  for h in $DRIVERS; do onhost $h "bash /tmp/kambench/tune.sh restore farm" | ind; done
  sshx $SUT bash /tmp/kambench/tune.sh restore sut | ind
  say "restored. sipp: $(sippn)"
  [ "$(cat $R/STATUS 2>/dev/null)" = RUNNING ] && echo ABORTED > $R/STATUS
}

# rig files onto every host
for h in $DRIVERS; do
  if [ $h = $LOCAL ]; then mkdir -p /tmp/kambench; cp $S/farm.sh $S/inv486.xml $S/tune.sh /tmp/kambench/
  else sshx $h mkdir -p /tmp/kambench; scp -q $S/farm.sh $S/inv486.xml $S/tune.sh root@$h:/tmp/kambench/ || exit 1; fi
done
sshx $SUT mkdir -p /tmp/kambench; scp -q $S/kamsut.sh $S/kam.cfg $S/tune.sh $S/pages.sh root@$SUT:/tmp/kambench/ || exit 1
# each point writes its arm's config (mpath of its build) to $KCFG before it starts
# CFGSRC: the config to run (default kam.cfg, children=8); the mpath is rewritten per arm
CFGSRC=${CFGSRC:-$S/kam.cfg}
armcfg(){ sed "s|/opt/kamailio-stock/|$1/|; s|10\.22\.20\.224|$SUT|g" $CFGSRC > $S/kam-run.cfg && /bin/grep -q "^children=" $S/kam-run.cfg && scp -q $S/kam-run.cfg root@$SUT:$KCFG; }
armcfg $KPREFIX || exit 1

b=$(drv_busy); [ -n "$b" ] && { say "drivers busy (host:sipp/make/cc1):$b - refusing"; exit 1; }
trap restore EXIT
echo RUNNING > $R/STATUS
say "rates [$RATES] arms [$ARMS] load ${LOADS}s per point, $PERUAC cps per UAC"
say "SUT: build $KPREFIX cfg $KCFG: $(sshx $SUT "$KPREFIX/sbin/kamailio -v | head -2 | tr '\n' ' '; cat $KPREFIX/BUILDINFO 2>/dev/null | tr '\n' ' '; grep mpath $KCFG; echo THP \$(cat /sys/kernel/mm/transparent_hugepage/enabled) shmem \$(cat /sys/kernel/mm/transparent_hugepage/shmem_enabled); uname -r")"
say "tuning apply:"
for h in $DRIVERS; do onhost $h "bash /tmp/kambench/tune.sh apply farm" | ind; done
sshx $SUT SUT_BUF=${SUT_BUF:-33554432} bash /tmp/kambench/tune.sh apply sut | ind

run_point(){ # <arm> <rate>
  arm=$1; rate=$2; tag=$arm-$rate; d=$R/$tag; mkdir -p $d
  for i in $(seq 1 120); do c=$(ci_busy); [ "$c" = 0 ] && break; [ $i = 1 ] && say "CI busy on the SUT ($c procs) - waiting"; sleep 30; done
  if [ "$c" != 0 ]; then say "CI BUSY SKIP $tag"; echo "skipped: CI busy" > $d/CI_SKIPPED; return 1; fi
  echo "ci_start=0" > $d/ci.txt
  N=$(( (rate + PERUAC - 1) / PERUAC )); per=$(( rate / N )); calls=$(( per * LOADS ))
  # UACs split evenly over the drivers, the remainder on the first
  declare -A NS; nd=0; for h in $DRIVERS; do nd=$(( nd + 1 )); done; left=$N; first=""
  for h in $DRIVERS; do NS[$h]=$(( N / nd )); left=$(( left - N / nd )); [ -z "$first" ] && first=$h; done; NS[$first]=$(( NS[$first] + left ))
  shares=$(for h in $DRIVERS; do printf '%s=%s ' ${h##*.} ${NS[$h]}; done)
  say "=== $tag: ${FLAGS[$arm]} | $N UACs x $per cps = $((N*per)) cps, drivers $shares, $calls calls each ==="
  ap=${APREFIX[$arm]:-$KPREFIX}
  armcfg $ap || { say "CFG COPY FAIL $tag"; return 1; }
  pm=${APAGES[$arm]:-$PAGES}
  if [ -n "$pm" ]; then
    SSHT=180 sshx $SUT bash /tmp/kambench/pages.sh set $pm > $d/pages.txt 2>&1
    cat $d/pages.txt | ind
    /bin/grep -q "^pages $pm:" $d/pages.txt || { say "PAGES FAIL $tag"; return 1; }
  else
    sshx $SUT bash /tmp/kambench/pages.sh show > $d/pages.txt 2>&1
  fi
  echo "build $ap" > $d/build.txt
  sshx $SUT PREFIX=$ap CFG=$KCFG bash /tmp/kambench/kamsut.sh start $tag ${FLAGS[$arm]} > $d/start.txt 2>&1
  cat $d/start.txt | head -4 | ind
  /bin/grep -qE 'procs=([5-9]|[1-9][0-9])\b' $d/start.txt || { say "START FAIL $tag"; sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh stop; return 1; }
  say "    socket: $(sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh sock)"
  sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh nstat > $d/ns0.txt
  t_launch=$(date +%s)
  for h in $DRIVERS; do [ ${NS[$h]} -gt 0 ] && onhost $h "bash /tmp/kambench/farm.sh launch $h $SUT:5070 ${NS[$h]} $per $calls $tag 15100" | ind; done
  # memory of the group every 5 s from launch to ~40 s after the load (MEMSAMPLE=1)
  ms=""; if [ "${MEMSAMPLE:-0}" = 1 ]; then rm -f $d/mem.txt; PREFIX=$ap CFG=$KCFG bash $S/memsample.sh $SUT $(( (LOADS + 40) / 5 )) 5 $t_launch $d/mem.txt & ms=$!; fi
  sleep 10
  python3 $S/probe.py $SUT 5070 100 $(( LOADS - 15 )) $d/probe.csv > $d/probe.out 2>&1 &
  pp=$!
  rm -f $d/sock.txt; bash $S/socksample.sh $SUT $(( (LOADS - 10) / 5 )) $t_launch $d/sock.txt &
  sk=$!
  sleep 5
  # window 1 (t=15..35 s): CPU, nothing attached
  # WCPU=1: per-worker ticks over the same window, for the spread table
  wp=""; if [ "${WCPU:-0}" = 1 ]; then sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh wcpu 20 > $d/wcpu.txt 2>&1 & wp=$!; fi
  s0=$(sippn); t0=$(sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh ticks); c0=$(sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh ctxsw)
  sleep 20
  t1=$(sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh ticks); c1=$(sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh ctxsw); s1=$(sippn)
  echo "cpu: $(python3 $S/cores.py "$t0" "$t1") | sipp at start [$s0] at end [$s1] | ctxsw=$(( ${c1:-0} - ${c0:-0} ))" | tee $d/cpu.txt | ind
  [ -n "$wp" ] && { wait $wp; echo "    workers: $(tr '\n' ' ' < $d/wcpu.txt)"; }
  if [ "$NOPERF" != 1 ]; then
  # window 2 (t=36..51 s): where the CPU goes
  sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh perfcpu $tag 15 | ind
  # window 3 (t=52..62 s): futex and sched_yield syscalls, context switches
  sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh perfstat $tag 10 | ind
  # window 4 (t=63..67 s): call graphs; window 5 (t=68 s, 0.3 s): who calls futex
  sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh perfcg $tag 4 | ind
  sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh perffx $tag 0.3 | ind
  echo "sipp after the perf windows: [$(sippn)]" | ind
  fi
  sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh backing > $d/backing.txt 2>&1
  tail -1 $d/backing.txt | ind
  sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh rpc core.shmmem > $d/shmmem.txt 2>&1
  sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh rpc tm.stats > $d/tmstats.txt 2>&1
  wpids=""; rm -f $d/wait*.txt
  for h in $DRIVERS; do SSHT=200 onhost $h "bash /tmp/kambench/farm.sh wait $tag 150" > $d/wait${h##*.}.txt & wpids="$wpids $!"; done
  for w in $wpids; do wait $w; done; wait $pp; wait $sk 2>/dev/null
  cat $d/wait*.txt | ind
  sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh nstat > $d/ns1.txt
  sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh rpc core.shmmem > $d/shmmem-end.txt 2>&1
  for h in $DRIVERS; do onhost $h "bash /tmp/kambench/farm.sh sum $tag"; done > $d/farm.txt 2>&1
  cat $d/farm.txt | ind
  c=$(ci_busy); echo "ci_end=$c" >> $d/ci.txt
  [ "$c" != 0 ] && { say "CI OVERLAP $tag ($c procs at the end) - point marked"; echo "CI started during the point" > $d/CI_OVERLAP; }
  b=$(drv_busy); echo "drv_end=${b:-none}" >> $d/ci.txt; [ -n "$b" ] && { say "DRIVER OVERLAP $tag ($b) - point marked"; echo "drivers busy at the end:$b" > $d/DRV_OVERLAP; }
  [ -n "$ms" ] && { wait $ms; say "    memory samples: $(wc -l < $d/mem.txt) (last: $(tail -1 $d/mem.txt | cut -c1-150))"; }
  sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh stop | ind
  if [ "$NOPERF" != 1 ]; then
  SSHT=600 sshx $SUT PREFIX=$KPREFIX CFG=$KCFG bash /tmp/kambench/kamsut.sh perfpost $tag | ind
  for f in cpu.txt stat.txt cg.txt fx.txt; do scp -q root@$SUT:/var/tmp/kambench/$tag.$f $d/perf-$f; done
  sshx $SUT rm -f /var/tmp/kambench/$tag.cpu.txt /var/tmp/kambench/$tag.stat.txt /var/tmp/kambench/$tag.cg.txt /var/tmp/kambench/$tag.fx.txt
  fi
  scp -q root@$SUT:/tmp/kambench/start-$tag.log $d/kamailio.log
  python3 -I $S/anal.py $d $LOADS | tee $d/point.txt | ind
}
# arm order alternates between rates, so no arm always runs first or last
n=0
for rate in $RATES; do
  order=$ARMS; [ $(( n % 2 )) = 1 ] && order=$(echo $ARMS | tr ' ' '\n' | tac | tr '\n' ' ')
  for arm in $order; do run_point $arm $rate; sleep 5; done
  n=$(( n + 1 ))
done
say "=== SUMMARY ==="; python3 -I $S/summary.py $R | tee $R/RESULTS.md
echo DONE > $R/STATUS; say "DONE"
