#!/usr/bin/env python3
"""Microsecond latency probe: INVITE->200 (tm) and BYE->200 (sl) round trips against the SUT, at a fixed modest rate,
run alongside the sipp load. Writes one line per transaction: kind,rtt_us. usage: probe.py <sut_ip> <sut_port> <rate/s> <seconds> <out.csv>"""
import socket, time, sys, random, select
ip, port, rate, secs, out = sys.argv[1], int(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4]), sys.argv[5]
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("192.0.2.22", 15070)); s.setblocking(False)
me = "192.0.2.22:15070"
def msg(method, callid, cseq, tag, branch, totag=""):
    to = "<sip:bench@%s:%d>%s" % (ip, port, (";tag=" + totag) if totag else "")
    return ("%s sip:bench@%s:%d SIP/2.0\r\nVia: SIP/2.0/UDP %s;branch=z9hG4bK%s;rport\r\nMax-Forwards: 70\r\n"
            "From: <sip:probe@%s>;tag=%s\r\nTo: %s\r\nCall-ID: %s\r\nCSeq: %d %s\r\nContact: <sip:probe@%s>\r\n"
            "Content-Length: 0\r\n\r\n" % (method, ip, port, me, branch, me, tag, to, callid, cseq, method, me)).encode()
def wait_reply(callid, deadline, final=False):
    while True:
        rem = deadline - time.perf_counter()
        if rem <= 0: return None
        r, _, _ = select.select([s], [], [], rem)
        if not r: return None
        data, _ = s.recvfrom(4096); t = time.perf_counter()
        if callid.encode() not in data: continue
        if final and data[:9] in (b"SIP/2.0 2", b"SIP/2.0 3", b"SIP/2.0 4", b"SIP/2.0 5", b"SIP/2.0 6"): return t, data
        if not final and data.startswith(b"SIP/2.0 200"): return t, data
def totag_of(data):
    for line in data.split(b"\r\n"):
        if line.lower().startswith(b"to:") and b"tag=" in line: return line.split(b"tag=")[1].split(b";")[0].decode()
    return ""
f = open(out, "w"); n = 0; to_inv = to_bye = 0
t_end = time.perf_counter() + secs; period = 1.0 / rate; nxt = time.perf_counter()
while time.perf_counter() < t_end:
    now = time.perf_counter()
    if now < nxt: time.sleep(min(nxt - now, 0.002)); continue
    nxt += period
    callid = "%x-%d@probe" % (random.getrandbits(48), n); tag = "%x" % random.getrandbits(32); n += 1
    br = "i%x" % random.getrandbits(40)
    t0 = time.perf_counter(); s.sendto(msg("INVITE", callid, 1, tag, br), (ip, port))
    r = wait_reply(callid, t0 + 2.0, final=True)
    if r is None: to_inv += 1; continue
    t1, data = r; f.write("INVITE,%d\n" % int((t1 - t0) * 1e6)); totag = totag_of(data)
    s.sendto(msg("ACK", callid, 1, tag, br, totag), (ip, port))
    t2 = time.perf_counter(); s.sendto(msg("BYE", callid, 2, tag, "b%x" % random.getrandbits(40), totag), (ip, port))
    r = wait_reply(callid, t2 + 2.0)
    if r is None: to_bye += 1; continue
    f.write("BYE,%d\n" % int((r[0] - t2) * 1e6))
f.close(); print("probe done: sent=%d invite_timeouts=%d bye_timeouts=%d" % (n, to_inv, to_bye))
