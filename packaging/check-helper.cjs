// Run with the bundled Node executable. Exercise the packaged service without
// contacting a real Roon server or opening the user's settings.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const http = require('node:http');
const { spawn } = require('node:child_process');
const { once } = require('node:events');

const service = path.resolve(process.argv[2]);
if (process.argv[3] === '--app-managed') {
  os.homedir = () => process.cwd();
  const Roon = require(path.join(service, 'node_modules/node-roon-api'));
  Roon.prototype.start_discovery = function () {};
  const listen = http.Server.prototype.listen;
  http.Server.prototype.listen = function (port, host, ready) {
    assert.equal(host, '127.0.0.1');
    return listen.call(this, 0, host, () => {
      ready();
      process.send(this.address().port);
      process.disconnect();
    });
  };
  require(path.join(service, 'daemon.js'));
} else {
  check().catch(error => {
    console.error(error);
    process.exitCode = 1;
  });
}

async function readJSON(url) {
  const [response] = await once(http.get(url), 'response');
  assert.equal(response.statusCode, 200);
  let body = '';
  for await (const chunk of response) body += chunk;
  return JSON.parse(body);
}

async function check() {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'roon-package-'));
  const child = spawn(process.execPath, ['--jitless', __filename, service, '--app-managed'], {
    cwd: directory,
    stdio: ['pipe', 'inherit', 'inherit', 'ipc'],
    timeout: 15000,
  });
  const exited = once(child, 'exit');
  try {
    const [port] = await once(child, 'message', { signal: AbortSignal.timeout(10000) });
    const base = 'http://127.0.0.1:' + port;
    const health = await readJSON(base + '/health');
    assert.equal(health.version, require(path.join(service, 'package.json')).version);
    assert.equal(health.ok, true);
    const status = await readJSON(base + '/status');
    assert.equal(status.paired, false);
    assert.equal(status.needs_setup, true);
    child.stdin.end();
    assert.deepEqual(await exited, [0, null]);
    console.log('Packaged helper passed startup, first-run status and shutdown checks.');
  } finally {
    if (child.exitCode === null) child.kill();
    fs.rmSync(directory, { recursive: true, force: true });
  }
}
