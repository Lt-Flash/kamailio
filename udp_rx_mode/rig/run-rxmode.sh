#!/bin/bash
# run-rxmode.sh: udp_rx_mode against udp_receiver_mode: PERUAC=250, so 120
# UACs at 30k and 180 at 45k calls/s, tlsf, 8 workers in every mode: shared,
# auto, hash, udp_receiver_mode 1 (one receiver process, 8 async workers of
# group udp) and udp_receiver_mode 2 (the listener in group g1, 8 async
# workers). inv486 tm mode, 50 s per point, no perf windows, context switches
# and per-process ticks over the 20 s CPU window. Points under
# $O/c8-<mode>/tlsf4k-<rate>/ (O, RATES, MODES, DRIVERS, SUT, KPREFIX from the
# environment).
set -u
S=${S:-$(cd "$(dirname "$0")" && pwd)}
export KPREFIX=${KPREFIX:-/opt/kamailio-udprx}
CORE=${CORE:-/opt/kamailio-udprx}
export SUT=${SUT:-192.0.2.26} DRIVERS=${DRIVERS:-192.0.2.28}
TS(){ date '+%F %H:%M:%S'; }
O=${O:-$S/results-rxmode}; mkdir -p $O
RATES=${RATES:-"30000 45000"}
# MODES: which of shared auto hash m1 m2 to run (default all), e.g. a rerun
MODES=${MODES:-"shared auto hash m1 m2"}
for wm in c8-shared:kam.cfg c8-auto:kam-auto.cfg c8-hash:kam-hash.cfg c8-m1:kam-m1.cfg c8-m2:kam-m2.cfg; do
	label=${wm%%:*}; cfg=${wm#*:}
	case " $MODES " in *" ${label#c8-} "*) ;; *) continue;; esac
	echo "[$(TS)] ===== $label ($cfg): tlsf, 250 calls/s per UAC, SUT $SUT, drivers $DRIVERS ====="
	R=$O/$label CORE=$CORE CFGSRC=$S/$cfg ARMS="tlsf4k" RATES="$RATES" PERUAC=250 NOPERF=1 WCPU=1 LOADS=50 SHM=4096 MEMSAMPLE=0 bash $S/run-core.sh
done
echo "[$(TS)] RXMODE-DONE"
