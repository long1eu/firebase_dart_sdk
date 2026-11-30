#!/usr/bin/env python3
"""b6_portable.py <compiled zzb>: loopback only. 2000 x connect and RST; a chunk error with 1 MiB behind it.
Linux: run in a network namespace with nothing but lo; it refuses to run otherwise. Exit 1 when a client writes a log line, sockets stay open, or the 400 is lost."""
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

def fds(pid):
    if sys.platform == 'linux':
        n = 0
        for f in os.listdir(f'/proc/{pid}/fd'):
            try: n += os.readlink(f'/proc/{pid}/fd/{f}').startswith('socket:')
            except OSError: pass
        return n
    return sum('TCP' in l for l in subprocess.run(['lsof', '-nP', '-p', str(pid)], capture_output=True, text=True).stdout.splitlines())
p, port = start(); time.sleep(1); a = fds(p.pid); n0 = len(open(B + '.log').read().splitlines())
for _ in range(2000):
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack('ii', 1, 0))
    try: s.connect(('127.0.0.1', port))
    except OSError: pass
    s.close()
time.sleep(2); L = open(B + '.log').read().splitlines()[n0:]; b = fds(p.pid); time.sleep(28); c = fds(p.pid)
print('connect+RST: new lines', len(L), L[:1], '| sockets before', a, 'after 2 s', b, 'after 30 s', c, '| alive', p.poll() is None, flush=True)
def send(h, n):
    s = socket.create_connection(('127.0.0.1', port)); o = b''
    try:
        s.sendall(h)
        for i in range(0, n, 65536): s.sendall(b'a' * 65536)
    except OSError: pass
    s.settimeout(4)
    try:
        while True:
            x = s.recv(9999)
            if not x: break
            o += x
    except OSError: pass
    s.close(); return o.startswith(b'HTTP/1.1 ')
H = b'POST /slow HTTP/1.1\r\nHost: x\r\n'
E = H + b'Transfer-Encoding: chunked\r\n\r\n2\r\naa\r\nZZ\r\n'
x = [send(E, 1 << 20) for _ in range(20)]; y = [send(E, 0) for _ in range(5)]
print('chunk error: answers with 1 MiB behind it', sum(x), 'of 20; with nothing behind it', sum(y), 'of 5'); p.kill()
sys.exit(bool(L) or c > a + 2 or sum(x) < 20)
