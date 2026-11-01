#!/usr/bin/env python3
"""Tables over every point.json under a results dir. usage: summary.py <results dir>"""
import sys, os, json, glob

R = sys.argv[1]
pts = []
for f in glob.glob(os.path.join(R, '*', 'point.json')):
	pts.append(json.load(open(f)))
pts.sort(key=lambda p: (int(p['tag'].split('-')[1]), p['tag'].split('-')[0]))


def g(p, k, fmt='%s'):
	v = p.get(k)
	return fmt % v if v is not None else '?'


print('## Load and CPU\n')
print('| point | achieved calls/s | ok | failed | sipp retrans | SUT rcvbuf drops | datagrams in/out per call | cores (window 1) | probe INVITE p50 / p99 us |')
print('|---|---|---|---|---|---|---|---|---|')
for p in pts:
	print('| %s | %.0f | %d | %d | %d | %d | %s / %s | %s | %s / %s |' % (
		p['tag'], p['achieved_cps'], p.get('ok', 0), p.get('failed', 0), p.get('retrans', 0), p['rcvbuf_err'],
		g(p, 'in_per_call', '%.2f'), g(p, 'out_per_call', '%.2f'), g(p, 'cores', '%.2f'),
		g(p, 'probe_p50_us'), g(p, 'probe_p99_us')))

print('\n## Where kamailio\'s CPU goes (perf cpu-clock 999 Hz for 15 s, % of kamailio samples)\n')
print('| point | kamailio cores (perf) | allocator | shm lock wrappers | pkg stats bookkeeping | kernel futex | kernel total |')
print('|---|---|---|---|---|---|---|')
for p in pts:
	s = p['share']
	print('| %s | %.2f | %.1f | %.1f | %.1f | %.1f | %.1f |' % (
		p['tag'], p['perf_kam_cores'], s.get('alloc', 0), s.get('shm wrapper', 0), s.get('alloc stats', 0),
		s.get('kernel futex', 0), s.get('kernel', 0)))

print('\n## Call graphs (cpu-clock, dwarf, 499 Hz for 4 s, % of kamailio samples)\n')
print('| point | samples | under any allocator (shm + pkg, incl. kernel) | under shm (alloc + lock + kernel) | of which leaf lock wrapper | leaf allocator | leaf kernel/libc | pkg allocator | timer process | timer in allocator |')
print('|---|---|---|---|---|---|---|---|---|---|')
for p in pts:
	c = p['cg']
	print('| %s | %d | %.1f | %.1f | %.1f | %.1f | %.1f | %.1f | %.1f | %.1f |' % (
		p['tag'], p['cg_samples'], c.get('under any allocator', 0), c.get('under shm (alloc + lock + kernel)', 0), c.get('  leaf shm wrapper (lock)', 0),
		c.get('  leaf allocator', 0), c.get('  leaf other (kernel futex, libc)', 0),
		c.get('under pkg allocator', 0), c.get('timer process', 0), c.get('  timer process in allocator', 0)))

print('\n## Locks: syscalls and context switches (10 s window)\n')
print('| point | futex/s | futex per call | sched_yield/s | context switches/s | per call | top futex callers (every call for 0.3 s, dwarf) |')
print('|---|---|---|---|---|---|---|')
for p in pts:
	print('| %s | %s | %s | %s | %s | %s | %s |' % (
		p['tag'], g(p, 'futex_per_s', '%.0f'), g(p, 'futex_per_call', '%.2f'), g(p, 'sched_yield_per_s', '%.0f'),
		g(p, 'cs_per_s', '%.0f'), g(p, 'cs_per_call', '%.2f'),
		'; '.join('%s %.0f%%' % (k, v) for k, v in p['fx_top'][:4])))

print('\n## Top symbols per point\n')
for p in pts:
	print('- **%s**: %s' % (p['tag'], ', '.join('%s %.1f%%' % (s, v) for s, dso, v in p['top'][:12])))
