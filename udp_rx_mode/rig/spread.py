# spread.py <points dir>...: two markdown tables from short-test points
# (cpu.txt with ctxsw, wcpu.txt, point.txt): cores and context switches per
# call, and the per-worker spread of CPU ticks over the 20 s window. Workers
# are the forked udp workers (child=N) or, under udp_receiver_mode, the async
# task workers (async=N); the receiver process (rx=N) is shown apart.
import os, re, sys

rows = []
for d in sys.argv[1:]:
    def rd(f):
        p = os.path.join(d, f)
        return open(p).read() if os.path.exists(p) else ''
    cpu, pt, wc = rd('cpu.txt'), rd('point.txt'), rd('wcpu.txt')
    m = re.search(r'cpu: ([\d.]+) cores over ([\d.]+) s', cpu)
    cores, dt = (float(m.group(1)), float(m.group(2))) if m else (0.0, 0.0)
    m = re.search(r'ctxsw=(\d+)', cpu)
    ctx = int(m.group(1)) if m else 0
    kv = dict(re.findall(r'(\w+)=([\d.]+)', pt.split('\n')[0] if pt else ''))
    m = re.search(r'p50=(\d+) p99=(\d+)', pt)
    p50, p99 = (m.group(1), m.group(2)) if m else ('-', '-')
    lt = re.findall(r'(child|async|rx)=\d+ ticks=(\d+)', wc)
    ticks = [int(t) for k, t in lt if k != 'rx'] or [int(t) for t in re.findall(r'ticks=(\d+)', wc)]
    rx = sum(int(t) for k, t in lt if k == 'rx') if any(k == 'rx' for k, t in lt) else None
    parts = os.path.normpath(d).split(os.sep)
    name = parts[-1] if re.match(r'(?:short-|alloc-|peers-|rxmode-final-|rxmode-)?c\d+-', parts[-1]) else '-'.join(parts[-2:])
    m = re.match(r'(?:short-|alloc-|peers-|rxmode-final-|rxmode-)?c(\d+)-(\w+)-(fm|qm|tlsf)4k-(\d+)', name)
    workers, mode, rate = (m.group(1), m.group(2), int(m.group(4))) if m else ('?', name, 0)
    if m and (m.group(3) != 'fm' or 'alloc' in d or 'peers' in d or 'rxmode' in d):
        mode = m.group(3) + ' ' + mode
    ach = float(kv.get('achieved', 0) or 0)
    calls_in_window = (ach if ach else rate) * dt
    rows.append(dict(w=int(workers) if workers != '?' else 0, mode=mode, rate=rate, cores=cores, dt=dt, ctx=ctx,
                     ctxpc=(ctx / calls_in_window) if calls_in_window else 0.0, ach=ach,
                     failed=kv.get('failed', '-'), retrans=kv.get('retrans', '-'), rbe=kv.get('rcvbuf_err', '-'),
                     p50=p50, p99=p99, ticks=ticks, rx=rx))
order = {'shared': 0, 'auto': 1, 'hash': 2, 'm1': 3, 'm2': 4}; aorder = {'fm': 0, 'qm': 1, 'tlsf': 2}
rows.sort(key=lambda r: (r['rate'], r['w'], aorder.get(r['mode'].split()[0], 9) if ' ' in r['mode'] else 0, order.get(r['mode'].split()[-1], 9)))

print('| workers | mode | calls/s | cores | failed | sipp retrans | socket drops | ctx switches per call | p50 / p99 us |')
print('|---|---|---|---|---|---|---|---|---|')
for r in rows:
    print('| %d | %s | %s | %.2f | %s | %s | %s | %.2f | %s / %s |' % (
        r['w'], r['mode'], format(r['rate'], ','), r['cores'], r['failed'], r['retrans'], r['rbe'], r['ctxpc'], r['p50'], r['p99']))
print()
print('| workers | mode | calls/s | ticks per worker in 20 s (worker 0..n-1) | min | max | max / mean | receiver process |')
print('|---|---|---|---|---|---|---|---|')
for r in rows:
    t = r['ticks']
    if not t:
        print('| %d | %s | %s | (no sample) | | | | |' % (r['w'], r['mode'], format(r['rate'], ',')))
        continue
    mean = sum(t) / len(t)
    print('| %d | %s | %s | %s | %d | %d | %.2f | %s |' % (
        r['w'], r['mode'], format(r['rate'], ','), ' '.join(str(x) for x in t), min(t), max(t), (max(t) / mean) if mean else 0,
        ('%d ticks (%.0f%%)' % (r['rx'], r['rx'] / 20.0)) if r['rx'] is not None else '-'))

# per-worker distribution: one table per (workers, rate), a row per mode, a
# cell per worker: busy % of the 20 s window and the calls/s its share of the
# workers' CPU implies at the achieved rate (ticks are 10 ms; 2000 = 100 %)
print()
groups = {}
for r in rows:
    groups.setdefault((r['w'], r['rate']), []).append(r)
for (w, rate), grp in sorted(groups.items()):
    print('**%d workers at %s calls/s: per-worker busy %% of the window (calls/s from the CPU share)**' % (w, format(rate, ',')))
    print()
    print('| mode | ' + ' | '.join('w%d' % i for i in range(w)) + ' | busiest / mean | receiver |')
    print('|---|' + '---|' * w + '---|---|')
    for r in grp:
        t = r['ticks']
        if not t:
            print('| %s | %s |' % (r['mode'], ' | '.join(['-'] * (w + 2))))
            continue
        tot = sum(t) or 1
        collapsed = r['ach'] and r['failed'] not in ('-', '0')
        cells = []
        for x in t:
            busy = x / 20.0  # % of the 20 s window (ticks of 10 ms)
            if collapsed:
                cells.append('%.0f%%' % busy)
            else:
                cells.append('%.0f%% (%s)' % (busy, format(int(round(x / tot * r['ach'])), ',')))
        print('| %s%s | %s | %.2f | %s |' % (r['mode'], ' (collapsed)' if collapsed else '', ' | '.join(cells), max(t) / (tot / len(t)),
                                        ('%.0f%%' % (r['rx'] / 20.0)) if r['rx'] is not None else '-'))
    print()
