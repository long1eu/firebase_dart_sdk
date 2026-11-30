#!/usr/bin/env python3
"""b1_portable.py <compiled zzb>: loopback only. B1 (a whole request, then RST) and its control (FIN).
Linux: run in a network namespace with nothing but lo; it refuses to run otherwise. Exit 1 when a request has no end."""
import os, socket, struct, subprocess, sys, time
B = os.path.abspath(sys.argv[1]); SB = '(version 1)(allow default)(deny network*)(allow network-bind)(allow network-inbound (local ip "localhost:*"))'
if sys.platform == 'linux':
    others = [n for _, n in socket.if_nameindex() if n != 'lo']
    if others: sys.exit('not isolated: ' + ','.join(others))
PRE = ['sandbox-exec', '-p', SB] if sys.platform == 'darwin' else []
def start():
    s = socket.socket(); s.bind(('127.0.0.1', 0)); port = s.getsockname()[1]; s.close(); log = open(B + '.log', 'w')
    p = subprocess.Popen(PRE + [B], env={'PORT': str(port)}, stdout=log, stderr=subprocess.DEVNULL)
    for _ in range(200):
        try: socket.create_connection(('127.0.0.1', port)).close(); return p, port
        except OSError: time.sleep(.05)
    sys.exit('the server did not start')
def head(path): return f'POST {path} HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\n\r\n'.encode()
def stats(port):
    s = socket.create_connection(('127.0.0.1', port)); s.settimeout(5); s.sendall(head('/stats') + b'{}'); o = b''
    try:
        while True:
            x = s.recv(9999)
            if not x: break
            o += x
    except OSError: pass
    s.close(); return o.split(b'\r\n\r\n')[-1].decode()
bad = 0
def case(path, how, n, delay):
    global bad; p, port = start()
    for i in range(0, n, 50):
        cs = []
        for _ in range(min(50, n - i)):
            c = socket.create_connection(('127.0.0.1', port)); c.sendall(head(path) + b'{}'); cs.append(c)
        time.sleep(delay)
        for c in cs:
            if how == 'rst': c.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack('ii', 1, 0))
            c.close()
    time.sleep(9); st = stats(port); t = time.time(); p.terminate()
    try: rc = p.wait(14)
    except subprocess.TimeoutExpired: rc = 'ALIVE'; p.kill()
    took = time.time() - t; last = (open(B + '.log').read().strip().splitlines() or ['-'])[-1]
    ok = rc == 0 and took < 3 and '"active":0' in last and f'"done":{n}' in st; bad += not ok
    print('ok  ' if ok else 'FAIL', path, how, n, f'delay {delay}', st, f'SIGTERM {rc} after {took:.1f} s', last, flush=True)
print(sys.platform, os.uname().release)
for a in (('/slow', 'close', 1, .3), ('/slow', 'close', 200, .3), ('/slow', 'rst', 1, .3), ('/slowempty', 'rst', 1, .3), ('/slow', 'rst', 200, .3), ('/slow', 'rst', 200, .02), ('/slow', 'rst', 1, .9)): case(*a)
print('FAILURES:', bad); sys.exit(bad > 0)
