"""Local fake of Installations, Remote Config fetch and Realtime (TLS), plus a plain HTTP control port.
fake.py cert key logfile tls_port control_port"""
import hashlib, json, os, ssl, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
cert, key, logfile, port, cport = sys.argv[1:6]
TEMPLATE = json.load(open(os.path.join(os.path.dirname(__file__), '..', 'examples',
    'flutterfire_remote_config_on_linux', 'remote_config_template.json')))
cond = threading.Condition(); state = {'version': 1}; lock = threading.Lock()
def log(**kw):
    with lock, open(logfile, 'a') as f: f.write(json.dumps({'t': round(time.time(), 3), **kw}) + '\n')
def side(fid): return 'B' if hashlib.sha256(fid.encode()).digest()[0] < 128 else 'A'
def entries(fid, v):
    out = {}
    for k, p in TEMPLATE['parameters'].items():
        c = (p.get('conditionalValues') or {})
        out[k] = (next(iter(c.values())) if side(fid) == 'B' and c else p['defaultValue'])['value']
    if v > 1: out['welcome_message'] = out['welcome_message'][:-1] + ', changed while running v%d)' % v
    return out
class H(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *a): pass
    def send(self, code, obj, **h):
        b = json.dumps(obj).encode(); self.send_response(code)
        self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(b)))
        for k, v in h.items(): self.send_header(k, v)
        self.end_headers(); self.wfile.write(b)
    def body(self):
        n = int(self.headers.get('Content-Length') or 0); raw = self.rfile.read(n)
        return json.loads(raw) if raw else {}
    def do_POST(self):
        host, b = self.headers.get('Host', ''), self.body()
        if host.startswith('firebaseinstallations.'):
            if self.path.endswith('/authTokens:generate'):
                log(call='token', path=self.path); return self.send(200, {'token': 'fake-token2', 'expiresIn': '604800s'})
            log(call='create_installation', fid=b.get('fid'), appId=b.get('appId'))
            return self.send(200, {'name': 'x', 'fid': b['fid'], 'refreshToken': 'fake-refresh',
                                   'authToken': {'token': 'fake-token', 'expiresIn': '604800s'}})
        if self.path.endswith(':fetch'):
            v, fid = state['version'], b['app_instance_id']; etag = 'etag-fake-%d-%s' % (v, side(fid))
            log(call='fetch', fid=fid, version=v, side=side(fid), type=self.headers.get('X-Firebase-RC-Fetch-Type'),
                ifNoneMatch=self.headers.get('If-None-Match'), auth=bool(self.headers.get('X-Goog-Firebase-Installations-Auth')))
            if self.headers.get('If-None-Match') == etag:
                return self.send(200, {'state': 'NO_CHANGE', 'templateVersion': str(v)}, ETag=etag)
            return self.send(200, {'state': 'UPDATE', 'templateVersion': str(v), 'entries': entries(fid, v)}, ETag=etag)
        if self.path.endswith(':streamFetchInvalidations'): return self.stream(b)
        log(call='UNKNOWN', host=host, path=self.path); self.send(404, {'error': {'code': 404, 'status': 'NOT_FOUND', 'message': 'fake'}})
    def stream(self, b):
        log(call='stream_open', fid=b.get('appInstanceId'), known=b.get('lastKnownVersionNumber'))
        known = int(b.get('lastKnownVersionNumber') or 0)
        self.send_response(200); self.send_header('Content-Type', 'application/json')
        self.send_header('Transfer-Encoding', 'chunked'); self.end_headers()
        def chunk(s): self.wfile.write(b'%x\r\n%s\r\n' % (len(s), s)); self.wfile.flush()
        try:
            chunk(b'[')
            while True:
                with cond:
                    cond.wait_for(lambda: state['version'] > known, timeout=20); v = state['version']
                if v > known:
                    known = v; chunk(b'{"latestTemplateVersionNumber":"%d"},\r\n' % v); log(call='stream_sent', version=v)
                else: chunk(b'\r\n')
        except OSError: log(call='stream_closed')
        self.close_connection = True
class C(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        with cond:
            if self.path == '/publish': state['version'] += 1
            log(call='publish', version=state['version']); cond.notify_all()
        self.send_response(200); self.end_headers(); self.wfile.write(str(state['version']).encode())
s = ThreadingHTTPServer(('127.0.0.1', int(port)), H); s.daemon_threads = True
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain(cert, key)
s.socket = ctx.wrap_socket(s.socket, server_side=True, do_handshake_on_connect=False)
threading.Thread(target=s.serve_forever, daemon=True).start()
log(call='server_start'); ThreadingHTTPServer(('127.0.0.1', int(cport)), C).serve_forever()
