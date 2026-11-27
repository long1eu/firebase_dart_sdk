// Official JS SDK (npm firebase, pinned in package.json) on Node. Same command line and
// one-JSON-line output as the Dart drivers: node driver.mjs --scenario=NAME --scenarios=FILE
// --endpoint=HOST:PORT
import {readFileSync} from 'node:fs';
import {createRequire} from 'node:module';
import {performance} from 'node:perf_hooks';
import {initializeApp, deleteApp} from 'firebase/app';
import {getDatabase, connectDatabaseEmulator, ref, set, update, push, get, onChildAdded, onValue,
  off, query, orderByChild, limitToLast, runTransaction} from 'firebase/database';

const require = createRequire(import.meta.url);
const args = Object.fromEntries(process.argv.slice(2).filter((a) => a.startsWith('--')).map((a) => {
  const i = a.indexOf('=');
  return [a.slice(2, i), a.slice(i + 1)];
}));
const sc = JSON.parse(readFileSync(args.scenarios, 'utf8'));
const s = sc.scenarios.find((x) => x.name === args.scenario);
const [host, portStr] = args.endpoint.split(':');
const port = Number(portStr);
const project = args.project ?? sc.project;
const version = require('firebase/package.json').version + ' / @firebase/database ' +
  require('@firebase/database/package.json').version;
// The Node build of @firebase/database installs faye-websocket as its WebSocket when it loads
// (setWebSocketImpl in dist/node-esm/index.node.esm.js), whether or not Node has a global
// WebSocket.
const fayeVersion = require('faye-websocket/package.json').version;
const transport = `faye-websocket ${fayeVersion} (Node build of @firebase/database)`;

const r3 = (x) => Math.round(x * 1000) / 1000;
/** p90 and p99 only from 20 values on (kit.dart minPercentileN). */
function stats(values) {
  const v = [...values].sort((a, b) => a - b);
  if (!v.length) return {n: 0};
  const q = (p) => {
    const pos = (v.length - 1) * p, lo = Math.floor(pos), hi = Math.ceil(pos);
    return v[lo] + (v[hi] - v[lo]) * (pos - lo);
  };
  const mean = v.reduce((a, b) => a + b, 0) / v.length;
  const ss = v.reduce((a, b) => a + (b - mean) ** 2, 0);
  const sd = v.length > 1 ? Math.sqrt(ss / (v.length - 1)) : 0;
  const tail = v.length >= 20 ? {p90: r3(q(0.9)), p99: r3(q(0.99))} : {};
  return {n: v.length, p50: r3(q(0.5)), ...tail, min: r3(v[0]), max: r3(v[v.length - 1]),
    mean: r3(mean), cv: mean === 0 ? 0 : r3(sd / mean)};
}
const out = {driver: 'js', version, scenario: args.scenario, status: 'ok', ops_total: 0,
  correct: true, metrics: {}, extra: {transport}};
const metric = (name, unit, values) => {
  out.metrics[name] = {unit, ...stats(values), values: values.length <= 50 ? values.map(r3) : null};
};
const payload = (i) => ({i, name: `item-${i}`, pad: 'x'.repeat(70)});

/** Same text and hash as canonicalHash in lib/kit.dart: FNV-1a 32 over a canonical form. */
function canonicalHash(value) {
  let h = 0x811c9dc5, n = 0;
  const add = (str) => {
    for (let i = 0; i < str.length; i++) h = Math.imul(h ^ str.charCodeAt(i), 0x01000193) >>> 0;
    n += str.length;
  };
  const walk = (v) => {
    if (v === null || v === undefined) add('n');
    else if (typeof v === 'boolean') add(v ? 't' : 'f');
    else if (typeof v === 'number') {
      add(`d${Number.isInteger(v) && Math.abs(v) < 2 ** 53 ? v.toFixed(0) : String(v)};`);
    }
    else if (typeof v === 'string') { add(`s${v.length}:`); add(v); }
    else if (typeof v === 'object') {
      add('{');
      for (const k of Object.keys(v).sort()) { add(`s${k.length}:`); add(k); walk(v[k]); }
      add('}');
    } else throw new Error(`cannot hash ${typeof v}`);
  };
  walk(value);
  return `fnv1a32:${h.toString(16).padStart(8, '0')}:${n}`;
}
/** Compares a value read with the orchestrator's hash; call it outside every timer. */
function checkData(label, value, want) {
  if (want == null) return;
  out.extra.data_checked = (out.extra.data_checked ?? 0) + 1;
  const got = canonicalHash(value);
  if (got !== want) {
    out.correct = false;
    out.extra.data_mismatch ??= `${label}: got ${got}, want ${want}`;
  }
}

let appN = 0;
function open() {
  const options = {projectId: project, databaseURL: `http://${host}:${port}?ns=${project}`};
  const app = initializeApp(options, `b${appN++}`);
  const db = getDatabase(app);
  connectDatabaseEmulator(db, host, port);
  return {app, db};
}
/** Resolves when .info/connected turns true (handshake done). */
function waitConnected(db) {
  return new Promise((resolve) => {
    const r = ref(db, '.info/connected');
    const cb = (snap) => {
      if (snap.val() === true) { off(r, 'value', cb); resolve(); }
    };
    onValue(r, cb);
  });
}
const ms = (t0) => performance.now() - t0;

/** One fresh client: open, wait for the handshake, read [path]; times of each phase from t0. */
async function freshRead(path) {
  const t0 = performance.now();
  const {app, db} = open();
  const open_ = ms(t0);
  await waitConnected(db);
  const connected = ms(t0);
  const snap = await get(ref(db, path));
  return {app, snap, t0, open: open_, connected, value: ms(t0)};
}

async function coldConnect() {
  const {runs, warmup, path} = s;
  const total = [], opened = [], conn = [], read = [];
  for (let r = 0; r < warmup + runs; r++) {
    const f = await freshRead(path);
    if (r === 0) out.extra.first_run_ms = r3(f.value);
    if (r >= warmup) {
      total.push(f.value); opened.push(f.open);
      conn.push(f.connected); read.push(f.value - f.connected);
    }
    out.ops_total++;
    checkData(`connect ${r}`, f.snap.val(), s.expect_hash);
    await deleteApp(f.app);
  }
  metric('connect_to_first_value_ms', 'ms', total);
  metric('open_ms', 'ms', opened);
  metric('connected_ms', 'ms', conn);
  metric('read_after_connect_ms', 'ms', read);
}

async function snapshot() {
  // fresh connection per run (the cache of an SDK that keeps data must not answer), then repeat
  // gets on one connection (JS get() asks the server every time)
  const {runs, warmup, path} = s;
  const m = {open: [], connected: [], read: [], get: [], getVal: [], val1: [], val2: []};
  for (let r = 0; r < warmup + runs; r++) {
    const f = await freshRead(path);
    const j = f.snap.val();
    const t2 = ms(f.t0);
    f.snap.val(); // val() builds a new object tree on every call
    const t3 = ms(f.t0);
    if (r >= warmup) {
      m.open.push(f.open); m.connected.push(f.connected); m.read.push(f.value - f.connected);
      m.get.push(f.value); m.getVal.push(t2); m.val1.push(t2 - f.value); m.val2.push(t3 - t2);
      out.extra.leaves = f.snap.size;
    }
    if (f.snap.size < 1 || typeof j !== 'object') out.correct = false;
    checkData(`fresh read ${r}`, j, s.expect_hash);
    out.ops_total++;
    await deleteApp(f.app);
  }
  metric('fresh_connection_open_ms', 'ms', m.open);
  metric('fresh_connection_connected_ms', 'ms', m.connected);
  metric('fresh_connection_read_ms', 'ms', m.read);
  metric('fresh_connection_get_ms', 'ms', m.get);
  metric('fresh_connection_get_plus_val_ms', 'ms', m.getVal);
  metric('first_val_ms', 'ms', m.val1);
  metric('second_val_ms', 'ms', m.val2);
  const {db} = open();
  await get(ref(db, 'bench/tiny'));
  const g = [];
  let last = null;
  for (let r = 0; r < warmup + runs; r++) {
    const t0 = performance.now();
    last = await get(ref(db, path));
    if (r >= warmup) g.push(ms(t0));
    out.ops_total++;
  }
  metric('get_ms_warm_connection', 'ms', g);
  checkData('last warm read', last.val(), s.expect_hash);
}

/** One write of op [s.op] with index [i] under [root]; the orchestrator checks the final state. */
function writeOp(db, i, root) {
  out.ops_total++;
  const p = payload(i);
  switch (s.op) {
    case 'set': return set(ref(db, `${root}/${i}`), p);
    case 'update':
      return update(ref(db, root), {[`${i}/i`]: i, [`${i}/name`]: p.name, [`${i}/pad`]: p.pad});
    case 'update_spread': return update(ref(db, `${root}/${i}`), p);
    case 'update_same': return update(ref(db, root), {'x/i': i, 'x/name': p.name, 'x/pad': p.pad});
    case 'push': return push(ref(db, root), p);
    default: throw new Error(`unknown write op ${s.op}`);
  }
}

async function write() {
  const {runs, warmup, path} = s;
  const {db} = open();
  await get(ref(db, 'bench/tiny'));
  for (let i = 0; i < warmup; i++) await writeOp(db, i, `${path}/warm`);
  const ack = [];
  for (let i = 0; i < s.seq_ops; i++) {
    const t0 = performance.now();
    await writeOp(db, i, `${path}/seq`);
    ack.push(ms(t0));
  }
  const tput = [];
  for (let r = 0; r < runs; r++) {
    const t0 = performance.now();
    const n = s.pipelined_ops;
    await Promise.all(Array.from({length: n}, (_, i) => writeOp(db, i, `${path}/p${r}`)));
    tput.push(s.pipelined_ops / (ms(t0) / 1000));
  }
  metric('seq_ack_ms', 'ms', ack);
  metric('pipelined_ops_per_s', 'ops/s', tput);
  out.extra.in_flight = s.pipelined_ops;
}

async function childEvents() {
  const {runs, path} = s;
  const a = open(), b = open();
  const rate = [], lat = [];
  await get(ref(b.db, 'bench/tiny'));
  let prefixRun = 'w0', got = 0, total = 0, initial = 0, resolveInitial, resolveAll;
  const initDone = new Promise((r) => (resolveInitial = r));
  let allDone = new Promise((r) => (resolveAll = r));
  const lref = ref(a.db, path);
  onChildAdded(lref, (snap) => {
    const now = performance.now();
    if (!snap.key.startsWith('w')) {
      if (++initial === 1000) resolveInitial();
      return;
    }
    if (!snap.key.startsWith(prefixRun)) return;
    lat.push(now - snap.val().ts);
    if (++got === total) resolveAll();
  });
  await initDone;
  for (let r = 0; r < runs; r++) {
    prefixRun = `w${r}_`;
    got = 0;
    total = s.writes;
    allDone = new Promise((res) => (resolveAll = res));
    const t0 = performance.now();
    const writes = [];
    for (let i = 0; i < total; i++) {
      const value = {ts: performance.now(), ...payload(i)};
      writes.push(set(ref(b.db, `${path}/${prefixRun}${i}`), value));
    }
    await Promise.all(writes);
    await allDone;
    rate.push(total / (ms(t0) / 1000));
    out.ops_total += total;
  }
  off(lref);
  metric('events_per_s', 'events/s', rate);
  metric('event_latency_ms', 'ms', lat);
  out.extra.note =
    'writer and listener are two connections in one process; all writes issued at once';
}

async function queryCell() {
  const {runs, warmup, path} = s;
  const {db} = open();
  await get(ref(db, 'bench/tiny'));
  const v = [];
  for (let r = 0; r < warmup + runs; r++) {
    const t0 = performance.now();
    const snap = await get(query(ref(db, path), orderByChild(s.child), limitToLast(s.limit + r)));
    const t = ms(t0);
    if (snap.size !== s.limit + r) out.correct = false;
    if (r >= warmup) v.push(t);
    out.ops_total++;
    checkData(`query ${r}`, snap.val(), s.expect_hashes?.[r]);
  }
  metric('query_ms', 'ms', v);
}

async function oneTxRun(conns, p, counters) {
  let committed = 0, aborted = 0;
  const failed = {};
  await set(ref(conns[0].db, p), 0);
  for (const c of conns) await get(ref(c.db, 'bench/tiny'));
  const t0 = performance.now();
  await Promise.all(conns.map(async (c) => {
    for (let i = 0; i < s.increments_per_client; i++) {
      try {
        const res = await runTransaction(ref(c.db, p), (cur) => {
          counters.calls++;
          return (cur ?? 0) + 1;
        });
        if (res.committed) { counters.commits++; committed++; } else aborted++;
      } catch (e) {
        const code = String(e && e.code ? e.code : e && e.message ? e.message : e);
        failed[code] = (failed[code] ?? 0) + 1;
      }
      out.ops_total++;
    }
  }));
  const elapsed = ms(t0);
  const fin = await get(ref(conns[0].db, p));
  const failedTotal = Object.values(failed).reduce((a, b) => a + b, 0);
  return {elapsed, run: {attempted: s.clients * s.increments_per_client, committed, aborted, failed,
    failed_total: failedTotal, final_value: fin.val(), expected_final_value: committed,
    final_equals_committed: fin.val() === committed}};
}

async function transaction() {
  const conns = Array.from({length: s.clients}, open);
  const total = [], txRuns = [];
  const counters = {calls: 0, commits: 0};
  for (let r = 0; r < s.runs; r++) {
    const {elapsed, run} = await oneTxRun(conns, `${s.path}/r${r}`, counters);
    total.push(elapsed);
    txRuns.push(run);
  }
  const sum = (k) => txRuns.reduce((a, x) => a + x[k], 0);
  const failedAll = {};
  for (const x of txRuns) {
    for (const [k, v] of Object.entries(x.failed)) failedAll[k] = (failedAll[k] ?? 0) + v;
  }
  out.extra.tx = {attempted: sum('attempted'), committed: sum('committed'), aborted: sum('aborted'),
    failed: failedAll, runs: txRuns};
  out.correct = txRuns.every((x) => x.final_equals_committed);
  metric('total_ms', 'ms', total);
  const {calls, commits} = counters;
  out.extra.retries_per_commit = r3((calls - commits) / Math.max(commits, 1));
  out.extra.commits_per_s = r3((s.clients * s.increments_per_client) /
    (total.reduce((a, b) => a + b, 0) / total.length / 1000));
}

const kinds = {
  // runtime and SDK modules loaded, no client opened: the RSS floor of this driver
  baseline: async () => {},
  cold_connect: coldConnect,
  snapshot,
  write,
  child_events: childEvents,
  query: queryCell,
  transaction,
};

try {
  const k = kinds[s.kind];
  if (k) {
    await k();
  } else {
    out.status = 'skipped';
    out.error = `unknown kind ${s.kind}`;
  }
} catch (e) {
  out.status = 'error';
  out.error = String(e && e.stack ? e.stack : e).split('\n').slice(0, 4).join(' | ');
}
out.rss_end_mb = r3(process.memoryUsage().rss / 1048576);
// ru_maxrss of this process; libuv reports it in KiB on every platform (checked on macOS: KiB, not
// bytes)
out.rss_max_mb = r3(process.resourceUsage().maxRSS / 1024);
console.log(JSON.stringify(out));
process.exit(0);
