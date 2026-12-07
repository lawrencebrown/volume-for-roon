'use strict';

const http = require('http');
const test = require('node:test');
const assert = require('node:assert/strict');
const { decodePathSegment, isAuthorizedRequest, isLoopbackHost, safeTokenEqual } = require('../lib/local-api');

test('compares local API tokens without accepting partial values', () => {
  assert.equal(safeTokenEqual('secret-token', 'secret-token'), true);
  assert.equal(safeTokenEqual('secret-token', 'secret'), false);
  assert.equal(safeTokenEqual('secret-token', undefined), false);
});

test('accepts only loopback Host headers', () => {
  assert.equal(isLoopbackHost('127.0.0.1:7878'), true);
  assert.equal(isLoopbackHost('localhost:7878'), true);
  assert.equal(isLoopbackHost('LOCALHOST'), true);
  assert.equal(isLoopbackHost('attacker.example:7878'), false);
  assert.equal(isLoopbackHost('127.0.0.1.attacker.example'), false);
  assert.equal(isLoopbackHost(undefined), false);
});

test('requires the token for every request except the health check', async t => {
  const server = http.createServer((req, res) => {
    res.statusCode = isAuthorizedRequest(req, 'secret-token') ? 200 : 401;
    res.end();
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => server.close());
  const address = server.address();
  const baseURL = `http://127.0.0.1:${address.port}`;
  const token = { 'X-Roon-Volume-Token': 'secret-token' };

  assert.equal((await fetch(`${baseURL}/health`)).status, 200);
  assert.equal((await fetch(`${baseURL}/health?x=1`)).status, 200);
  assert.equal((await fetch(`${baseURL}/status`)).status, 401);
  assert.equal((await fetch(`${baseURL}/search?q=ab`)).status, 401);
  assert.equal((await fetch(`${baseURL}/image/abc`)).status, 401);
  assert.equal((await fetch(`${baseURL}/health`, { method: 'POST' })).status, 401);
  assert.equal((await fetch(`${baseURL}/status`, { headers: token })).status, 200);
  assert.equal((await fetch(`${baseURL}/up`, { method: 'POST' })).status, 401);
  assert.equal((await fetch(`${baseURL}/up`, { method: 'POST', headers: token })).status, 200);
  const rebound = await new Promise((resolve, reject) => {
    http.get({ host: '127.0.0.1', port: address.port, path: '/health', headers: { Host: 'attacker.example' } }, res => {
      res.resume();
      resolve(res.statusCode);
    }).on('error', reject);
  });
  assert.equal(rebound, 401);
});

test('decodes path segments without throwing on malformed escapes', () => {
  assert.equal(decodePathSegment('Living%20Room'), 'Living Room');
  assert.equal(decodePathSegment('%'), null);
  assert.equal(decodePathSegment('%E0%A4%A'), null);
});
