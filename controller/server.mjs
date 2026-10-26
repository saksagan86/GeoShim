// Local-only browser controller for GeoShim. Node 20+, no npm dependencies.
// Phone access uses the user's own SSH key; the app never stores passwords.
import http from 'node:http';
import { readFile } from 'node:fs/promises';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HOST = '127.0.0.1';
const PORT = Number(process.env.GEOSHIM_PORT || '8765');
const TARGET = process.env.GEOSHIM_SSH_TARGET || '';
const BIN = process.env.GEOSHIM_BIN || 'geoshim';
const SSH_PORT = Number(process.env.GEOSHIM_SSH_PORT || '22');
const DRY_RUN = process.env.GEOSHIM_DRY_RUN === '1';
const PAGE = fileURLToPath(new URL('./index.html', import.meta.url));
let lastDryFix = null;

if (!Number.isInteger(PORT) || PORT < 1024 || PORT > 65535) throw Error('Invalid GEOSHIM_PORT');
if (!Number.isInteger(SSH_PORT) || SSH_PORT < 1 || SSH_PORT > 65535) throw Error('Invalid GEOSHIM_SSH_PORT');
if (!/^[a-zA-Z0-9_./-]+$/.test(BIN)) throw Error('Invalid GEOSHIM_BIN');
if (TARGET && !/^[a-zA-Z0-9_.-]+@[a-zA-Z0-9_.-]+$/.test(TARGET)) throw Error('Invalid GEOSHIM_SSH_TARGET');

// SSH itself is spawned without a local shell. Each remote argument is quoted
// separately to avoid interpreting coordinate values as shell syntax.
function quote(value) {
  return "'" + String(value).replaceAll("'", "'\\''") + "'";
}

function execute(command, args = []) {
  if (DRY_RUN) {
    if (command === 'start' || command === 'move') {
      lastDryFix = { latitude: Number(args[1]), longitude: Number(args[3]), enabled: true, continuous_mode: command === 'move' };
    }
    if (command === 'stop') lastDryFix = null;
    return Promise.resolve(command === 'status'
      ? JSON.stringify(lastDryFix || { enabled: false, has_coordinate: false })
      : 'DRY RUN geoshim ' + command);
  }
  if (!TARGET) return Promise.reject(Error('Set GEOSHIM_SSH_TARGET first'));
  const remoteCommand = [BIN, command, ...args].map(quote).join(' ');
  const sshArgs = ['-p', String(SSH_PORT), '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5', TARGET, remoteCommand];
  return new Promise((resolve, reject) => {
    const child = spawn('ssh', sshArgs, { shell: false, windowsHide: true });
    let output = '', errors = '';
    let timedOut = false;
    const timer = setTimeout(() => { timedOut = true; child.kill(); }, 9000);
    child.stdout.on('data', d => { output = (output + d.toString()).slice(-3000); });
    child.stderr.on('data', d => { errors = (errors + d.toString()).slice(-3000); });
    child.on('error', e => { clearTimeout(timer); reject(e); });
    child.on('close', code => {
      clearTimeout(timer);
      if (code === 0) resolve(output.trim());
      else reject(Error(timedOut ? 'SSH timed out' : 'geoshim/SSH failed: ' + (errors || output || code)));
    });
  });
}
function numeric(value, min, max, name) {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < min || value > max) {
    throw Error('Invalid ' + name);
  }
  return value.toFixed(7);
}
async function jsonBody(req) {
  if (!req.headers['content-type']?.startsWith('application/json')) throw Error('Expected JSON body');
  let value = '';
  for await (const part of req) {
    value += part.toString();
    if (value.length > 2048) throw Error('Request too large');
  }
  return JSON.parse(value);
}
function respond(res, status, body) {
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff'
  });
  res.end(JSON.stringify(body));
}

http.createServer(async (req, res) => {
  try {
    const origin = req.headers.origin;
    if (origin && origin !== 'http://' + HOST + ':' + PORT && origin !== 'http://localhost:' + PORT) {
      return respond(res, 403, { error: 'Origin denied' });
    }
    const path = new URL(req.url || '/', 'http://' + HOST + ':' + PORT).pathname;
    if (req.method === 'GET' && path === '/') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
      return res.end(await readFile(PAGE));
    }
    if (req.method === 'GET' && path === '/api/health') {
      return respond(res, 200, { dryRun: DRY_RUN, configured: DRY_RUN || Boolean(TARGET) });
    }
    if (req.method === 'GET' && path === '/api/status') {
      const output = await execute('status', ['--json']);
      return respond(res, 200, { status: JSON.parse(output) });
    }
    if (req.method === 'POST' && path === '/api/stop') {
      return respond(res, 200, { ok: true, output: await execute('stop') });
    }
    if (req.method === 'POST' && (path === '/api/start' || path === '/api/move')) {
      const payload = await jsonBody(req);
      const args = [
        '-x', numeric(payload.lat, -90, 90, 'latitude'),
        '-y', numeric(payload.lon, -180, 180, 'longitude')
      ];
      if (path === '/api/move') {
        args.push('--speed', numeric(payload.speed ?? 0, 0, 20, 'speed'));
        args.push('--course', numeric(payload.course ?? -1, -1, 360, 'course'));
      }
      return respond(res, 200, { ok: true, output: await execute(path === '/api/start' ? 'start' : 'move', args) });
    }
    return respond(res, 404, { error: 'Not found' });
  } catch (err) {
    return respond(res, 400, { error: String(err.message || err) });
  }
}).listen(PORT, HOST, () => {
  console.log('GeoShim Controller: http://' + HOST + ':' + PORT);
  console.log(DRY_RUN ? 'DRY RUN, no phone commands.' : 'SSH target: ' + (TARGET || 'NOT SET'));
});
