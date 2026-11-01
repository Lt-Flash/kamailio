#!/usr/bin/env python3
"""One point of the Kamailio tm-mode profile: load figures, CPU, where kamailio's
CPU goes (allocator, shm lock wrappers, pkg-stats bookkeeping, kernel futex),
futex/sched_yield syscall rates and who makes the futex calls.
usage: anal.py <point dir> <load seconds>   writes point.json next to the inputs"""
import sys, os, re, json, collections

d, loads = sys.argv[1], float(sys.argv[2])
tag = os.path.basename(d.rstrip('/'))


def rd(f):
	p = os.path.join(d, f)
	return open(p).read() if os.path.exists(p) else ''


out = {'tag': tag}

# --- load and CPU -------------------------------------------------------
m = re.search(r'cpu: ([\d.]+) cores over ([\d.]+) s', rd('cpu.txt'))
out['cores'] = float(m.group(1)) if m else None
sip = re.search(r'sipp at start \[(.*?)\] at end \[(.*?)\]', rd('cpu.txt'))
out['sipp_window1'] = sip.groups() if sip else None
tot = collections.Counter()
for line in rd('farm.txt').splitlines():
	for k in ('instances', 'created', 'ok', 'failed', 'retrans', 'maxretrans_fail'):
		mm = re.search(r'\b%s=(\d+)' % k, line)
		if mm:
			tot[k] += int(mm.group(1))
out.update(tot)
out['achieved_cps'] = tot['created'] / loads if loads else 0
ns = {}
for w in ('ns0', 'ns1'):
	ns[w] = {k: int(v) for k, v in re.findall(r'(\w+)=(\d+)', rd(w + '.txt'))}
dl = lambda k: ns['ns1'].get(k, 0) - ns['ns0'].get(k, 0)
out['rcvbuf_err'] = dl('UdpRcvbufErrors')
out['sndbuf_err'] = dl('UdpSndbufErrors')
out['in_per_call'] = dl('UdpInDatagrams') / tot['created'] if tot['created'] else None
out['out_per_call'] = dl('UdpOutDatagrams') / tot['created'] if tot['created'] else None
vals = collections.defaultdict(list)
for line in rd('probe.csv').splitlines():
	try:
		k, v = line.split(',')
		vals[k].append(int(v))
	except ValueError:
		pass


def pq(a, q):
	a = sorted(a)
	return a[min(len(a) - 1, int(q / 100.0 * len(a)))] if a else None


out['probe_n'] = len(vals['INVITE'])
out['probe_p50_us'] = pq(vals['INVITE'], 50)
out['probe_p99_us'] = pq(vals['INVITE'], 99)
out['probe_out'] = rd('probe.out').strip()

# --- where kamailio's CPU goes (cpu-clock samples, no call graph) ---------
ALLOC = re.compile(r'^(qm|fm|tlsf)_')
WRAP = re.compile(r'^(qm|fm|tlsf)_shm_')
STATS = re.compile(r'^((qm|fm|tlsf)_(info|available|status|sums)|sr_event_exec|pkg_proc_update_stats)$')
cat = collections.Counter()
sym = collections.Counter()
allc = 0
kam = 0
for line in rd('perf-cpu.txt').splitlines():
	mm = re.match(r'\s*(\d+)\s+(\S+)\s+(\S+)\s+\[([.k])\]\s+(.*)$', line)
	if not mm:
		continue
	n, comm, dso, space, s = int(mm.group(1)), mm.group(2), mm.group(3), mm.group(4), mm.group(5).strip()
	allc += n
	if comm != 'kamailio':
		continue
	kam += n
	sym[(dso, s)] += n
	if space == 'k':
		cat['kernel'] += n
		if 'futex' in s:
			cat['kernel futex'] += n
		continue
	if STATS.match(s):
		cat['alloc stats'] += n
	elif WRAP.match(s):
		cat['shm wrapper'] += n
	elif ALLOC.match(s):
		cat['alloc'] += n
	elif s.startswith('mem') and 'libc' in dso:
		cat['libc mem*'] += n
pct = lambda n: 100.0 * n / kam if kam else 0
out['perf_kam_samples'] = kam
out['perf_all_samples'] = allc
out['perf_kam_cores'] = kam / (999.0 * 15)
out['share'] = {k: round(pct(v), 2) for k, v in cat.items()}
out['top'] = [(s, dso, round(pct(n), 2)) for (dso, s), n in sym.most_common(25)]

# --- futex / sched_yield / context switches -------------------------------
st = {}
for line in rd('perf-stat.txt').splitlines():
	f = line.split(',')
	if len(f) >= 3 and f[0].replace('.', '', 1).isdigit():
		st[f[2]] = float(f[0])
cps = out['achieved_cps'] or 1
for k, name in (('syscalls:sys_enter_futex', 'futex'), ('syscalls:sys_enter_sched_yield', 'sched_yield'),
		('context-switches', 'cs')):
	if k in st:
		out[name + '_per_s'] = st[k] / 10.0
		out[name + '_per_call'] = st[k] / 10.0 / cps
if 'task-clock' in st:
	out['stat_cores'] = st['task-clock'] / 1000.0 / 10.0


# --- call graphs: shm vs pkg allocator time -------------------------------
def samples(text):
	cur = None
	for line in text.splitlines():
		if not line.strip():
			if cur:
				yield cur
			cur = None
			continue
		if not line.startswith('\t'):
			# a sample's first line: the comm, perhaps right-aligned
			if cur:
				yield cur
			cur = {'comm': line.split()[0], 'frames': []}
			continue
		if cur is None:
			continue
		toks = line.split()
		if not toks:
			continue
		t = toks[1] if re.match(r'^[0-9a-f]+$', toks[0]) and len(toks) > 1 else toks[0]
		cur['frames'].append(re.sub(r'\+0x[0-9a-f]+$', '', t))
	if cur:
		yield cur


cg = collections.Counter()
n_cg = 0
for smp in samples(rd('perf-cg.txt')):
	if smp['comm'] != 'kamailio' or not smp['frames']:
		continue
	n_cg += 1
	fr = smp['frames']
	leaf = fr[0]
	# shm, by the wrapper or by the caller: tm frees whole transactions with
	# shm_free_unsafe(), which calls the manager's free directly
	in_alloc = any(ALLOC.match(x) for x in fr)
	in_shm = in_alloc and any(WRAP.match(x) or 'shm' in x or 'free_cell' in x or x.endswith('_unsafe') for x in fr)
	if in_alloc:
		# comparable across managers: any allocator frame on the stack,
		# shm or pkg, with the kernel time under it
		cg['under any allocator'] += 1
	if any(x in ('wait_handler', 'timer_main_ctx', 'slow_timer_main') for x in fr):
		cg['timer process'] += 1
		if in_alloc:
			cg['  timer process in allocator'] += 1
	if in_shm:
		cg['under shm (alloc + lock + kernel)'] += 1
		if WRAP.match(leaf):
			cg['  leaf shm wrapper (lock)'] += 1
		elif ALLOC.match(leaf):
			cg['  leaf allocator'] += 1
		else:
			cg['  leaf other (kernel futex, libc)'] += 1
	elif in_alloc:
		cg['under pkg allocator'] += 1
out['cg_samples'] = n_cg
out['cg'] = {k: round(100.0 * v / n_cg, 2) if n_cg else 0 for k, v in cg.items()}

# --- who makes the futex calls ----------------------------------------------
fx = collections.Counter()
n_fx = 0
SKIP = re.compile(r'^(\[unknown\]|syscall|__syscall.*|sys_futex|futex_get|futex_release|lock_get|lock_release|entry_SYSCALL.*|do_syscall.*|x64_sys_call|__x64_sys_futex|do_futex|__futex.*|syscall_trace_enter.*|perf_syscall_enter|trace_.*|__traceiter.*)$')
for smp in samples(rd('perf-fx.txt')):
	if smp['comm'] != 'kamailio':
		continue
	n_fx += 1
	who = next((x for x in smp['frames'] if not SKIP.match(x) and not x.startswith('futex')), '?')
	if WRAP.match(who):
		who = 'shm allocator lock (%s)' % who
	fx[who] += 1
out['fx_samples'] = n_fx
out['fx_top'] = [(k, round(100.0 * v / n_fx, 1)) for k, v in fx.most_common(8)] if n_fx else []

json.dump(out, open(os.path.join(d, 'point.json'), 'w'), indent=1)
sh = out['share']
print('RESULT %-9s cores=%s achieved=%.0f/s ok=%d failed=%d retrans=%d rcvbuf_err=%d in/call=%s out/call=%s probe p50=%s p99=%s us' % (
	tag, out['cores'], out['achieved_cps'], tot['ok'], tot['failed'], tot['retrans'], out['rcvbuf_err'],
	('%.2f' % out['in_per_call']) if out['in_per_call'] else '?', ('%.2f' % out['out_per_call']) if out['out_per_call'] else '?',
	out['probe_p50_us'], out['probe_p99_us']))
print('  cpu share (of kamailio samples=%d, %.2f cores): alloc %.1f%% | shm wrapper %.1f%% | alloc stats %.1f%% | kernel futex %.1f%% | kernel all %.1f%%' % (
	kam, out['perf_kam_cores'], sh.get('alloc', 0), sh.get('shm wrapper', 0), sh.get('alloc stats', 0), sh.get('kernel futex', 0), sh.get('kernel', 0)))
print('  syscalls: futex %s/s (%s/call), sched_yield %s/s, context switches %s/s (%s/call)' % (
	round(out.get('futex_per_s', 0)), round(out.get('futex_per_call', 0), 2), round(out.get('sched_yield_per_s', 0)),
	round(out.get('cs_per_s', 0)), round(out.get('cs_per_call', 0), 2)))
print('  call graphs (n=%d): %s' % (n_cg, ', '.join('%s %.1f%%' % kv for kv in out['cg'].items())))
print('  futex callers (n=%d): %s' % (n_fx, ', '.join('%s %.1f%%' % kv for kv in out['fx_top'])))
print('  top: %s' % ', '.join('%s %.1f%%' % (s, p) for s, dso, p in out['top'][:10]))
