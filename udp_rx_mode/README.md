# udp_rx_mode: per-worker udp sockets, random or hash steering

Kamailio PR branch `udp_rx_mode`, commit cedb44b3aa on master 4c694a07e3. The
measured build (udprx4) is the same change on master 1458d627d4.

New core parameter `udp_rx_mode`, default `shared` (current behaviour).

- `shared`: one socket per UDP listener, read by every worker.
- `auto`: a SO_REUSEPORT socket per forked UDP worker; a 3-instruction cBPF
  program (SO_ATTACH_REUSEPORT_CBPF) picks a uniformly random member per datagram.
- `hash`: a SO_REUSEPORT socket per worker; the kernel's 4-tuple hash picks,
  so a peer stays on one worker.

Kernel requirements, probed at startup, fallbacks logged as warnings:

- `auto` and `hash` need SO_REUSEPORT (Linux 3.9); without it, or on another
  platform, both fall back to `shared`.
- `auto` also needs SO_ATTACH_REUSEPORT_CBPF for UDP (Linux 4.5); without it,
  `auto` falls back to `hash`.
- Both fall back to `shared` for multicast listeners, in no-fork mode, with
  `udp_receiver_mode=1`, and on the grouped listeners of
  `udp_receiver_mode=2` (its ungrouped listeners get the per-worker sockets).

Relation to `udp_receiver_mode`: `udp_receiver_mode` keeps the shared socket
and moves the reading into one receiver thread, which hands each datagram to
async workers over a socketpair.

`udp_rx_mode` `auto` and `hash` keep the forked workers and give each its
own socket.

Both are measured below, `udp_receiver_mode` with 8 async workers to match
the 8 forked ones:

- mode 1: `async_workers_group="name=udp;workers=8"`
- mode 2: the listener in a group with 8 async workers

Configuration example:

```
children=8
udp_rx_mode="auto"
listen=udp:10.0.0.1:5060
```

Test setup:

- SUT: 16 vCPU KVM guest, Linux 6.12, 8 UDP workers, tlsf
- Load: INVITE answered 486 by tm, 250 calls/s per sipp UAC, 120 UACs at 30k
  and 180 at 45k, three driver hosts
- Point: 50 s of load, CPU of the kamailio processes over a 20 s window

| calls/s | build, mode | cores | ctx switches per call | sipp retrans | socket drops | p50 / p99 us |
|---|---|---|---|---|---|---|
| 30,000 | master, unpatched | 2.51 | 1.52 | 0 | 0 | 311 / 638 |
| 30,000 | `shared` | 2.48 | 1.32 | 0 | 0 | 304 / 691 |
| 30,000 | `auto` | 2.25 | 1.15 | 0 | 0 | 322 / 679 |
| 30,000 | `hash` | 2.09 | 1.03 | 0 | 0 | 311 / 765 |
| 30,000 | `udp_receiver_mode=1` | 3.08 | 2.15 | 0 | 0 | 371 / 905 |
| 30,000 | `udp_receiver_mode=2` | 3.08 | 2.12 | 0 | 0 | 415 / 1461 |
| 45,000 | master, unpatched | 3.58 | 1.33 | 0 | 0 | 299 / 648 |
| 45,000 | `shared` | 3.20 | 1.05 | 0 | 0 | 345 / 874 |
| 45,000 | `auto` | 3.29 | 0.99 | 0 | 0 | 312 / 787 |
| 45,000 | `hash` | 3.07 | 0.90 | 0 | 0 | 306 / 1117 |
| 45,000 | `udp_receiver_mode=1` | 4.49 | 2.26 | 266,795 | 443,810 | 445 / 6995 |
| 45,000 | `udp_receiver_mode=2` | 4.35 | 2.11 | 235,319 | 391,699 | 482 / 12574 |

All rows: 0 failed calls. The shared socket (unpatched and `shared`) varies
between runs at 45k, 3.20 to 3.58 cores over three runs; `auto` and `hash`
repeat within 0.1.

Limits:

- A stalled worker cannot hand its queue to an idle one: with few flows and
  f_malloc at 45k, `auto` and `hash` lost calls where `shared` held.
- `shared` has the lowest p99 near saturation. Hence the default.
- `hash` needs many peers for an even spread.
- No EPOLLEXCLUSIVE mode (one shared socket, the workers woken one at a
  time, Linux 4.5): Kamailio's UDP workers block in recvfrom() and do not
  epoll the socket.

## Files

- tables.md: the table above plus per-process ticks (spread.py output)
- run-rxmode-final.log: the run as it printed
- points/c8-<mode>-tlsf4k-<rate>/: one directory per point (mode: stock,
  shared, shared-r2, auto, hash, m1, m2); point.txt (summary), cpu.txt (cores,
  context switches), wcpu.txt (ticks per process), farm.txt (sipp totals),
  probe.csv (latency samples), kamailio.log, start.txt, ns0/ns1.txt (nstat)
- rig/: run-rxmode.sh (MODES, RATES, O, DRIVERS, SUT) over run-core.sh;
  farm.sh (sipp launch, STAGGER), kamsut.sh (runs on the SUT: start, stop,
  ticks, ctxsw, wcpu, sockets), tune.sh, pages.sh, anal.py, spread.py,
  cores.py, probe.py, socksample.sh, memsample.sh, summary.py, inv486.xml;
  configs kam.cfg (shared), kam-auto.cfg, kam-hash.cfg, kam-m1.cfg, kam-m2.cfg
- Hosts are documentation addresses (192.0.2.x); the SUT and the three sipp
  drivers are the same VM class.

## The run behind the table with the stock build (2026-11-01, run-rxmode-final.log, points/)

Both rates from the same three drivers (222, 223, 208; 225 was building
the stock control), staggered launches, plus unpatched master 1458d627d4
(/opt/kamailio-stock, built 20:03 on 225, 0 warnings,
build-stock1458.log) as the control. shared at 30k was marked CI_OVERLAP
(a CI job started on 226 at its end, 2.47 cores) and rerun last (2.48,
points/c8-shared-r2-*); the table uses the rerun. Every SUT
log is 157 to 160 bytes. 

| workers | mode | calls/s | cores | failed | sipp retrans | socket drops | ctx switches per call | p50 / p99 us |
|---|---|---|---|---|---|---|---|---|
| 0 | rxmode-final-c8-shared-r2-tlsf4k-30000 | 0 | 2.48 | 0 | 0 | 0 | 1.32 | 304 / 691 |
| 8 | tlsf auto | 30,000 | 2.25 | 0 | 0 | 0 | 1.15 | 322 / 679 |
| 8 | tlsf hash | 30,000 | 2.09 | 0 | 0 | 0 | 1.03 | 311 / 765 |
| 8 | tlsf m1 | 30,000 | 3.08 | 0 | 0 | 0 | 2.15 | 371 / 905 |
| 8 | tlsf m2 | 30,000 | 3.08 | 0 | 0 | 0 | 2.12 | 415 / 1461 |
| 8 | tlsf stock | 30,000 | 2.51 | 0 | 0 | 0 | 1.52 | 311 / 638 |
| 8 | tlsf shared | 45,000 | 3.20 | 0 | 0 | 0 | 1.05 | 345 / 874 |
| 8 | tlsf auto | 45,000 | 3.29 | 0 | 0 | 0 | 0.99 | 312 / 787 |
| 8 | tlsf hash | 45,000 | 3.07 | 0 | 0 | 0 | 0.90 | 306 / 1117 |
| 8 | tlsf m1 | 45,000 | 4.49 | 0 | 266795 | 443810 | 2.26 | 445 / 6995 |
| 8 | tlsf m2 | 45,000 | 4.35 | 0 | 235319 | 391699 | 2.11 | 482 / 12574 |
| 8 | tlsf stock | 45,000 | 3.58 | 0 | 0 | 0 | 1.33 | 299 / 648 |

Stock and the patched default agree at 30k (2.51 against 2.48). At 45k the
shared socket varies between runs, 3.51 (19:51), 3.20 (20:04) and 3.58
(stock, 20:20), while auto (3.32, 3.29) and hash (3.16, 3.07) repeat within
0.1; the PR table says so rather than claim a shared/auto gap at 45k. The
receiver modes drop at their socket at 45k with smooth input, 392k to
444k datagrams, p99 7 to 13 ms. This is the set in the PR text.

