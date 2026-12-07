'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { SEARCH_HINT_MS, connectedCoreCount, roonNotFound } = require('../lib/discovery');

test('reports Roon as not found only after searching for a while', () => {
  const start = 1000;
  const state = { paired: false, connectedCores: 0, unpairedSince: start };
  assert.equal(roonNotFound({ ...state, now: start + SEARCH_HINT_MS - 1 }), false);
  assert.equal(roonNotFound({ ...state, now: start + SEARCH_HINT_MS + 1 }), true);
});

test('does not report Roon as not found when a core is connected or paired', () => {
  const late = { unpairedSince: 0, now: SEARCH_HINT_MS * 2 };
  assert.equal(roonNotFound({ ...late, paired: false, connectedCores: 1 }), false);
  assert.equal(roonNotFound({ ...late, paired: true, connectedCores: 0 }), false);
  assert.equal(roonNotFound({ paired: true, connectedCores: 0, unpairedSince: null, now: 0 }), false);
});

test('counts discovered core connections defensively', () => {
  assert.equal(connectedCoreCount({ _sood_conns: { a: {}, b: {} } }), 2);
  assert.equal(connectedCoreCount({}), 0);
  assert.equal(connectedCoreCount(null), 0);
});

test('waits to search only on a fresh install that asked to wait', () => {
  const { shouldDeferDiscovery } = require('../lib/discovery');
  assert.equal(shouldDeferDiscovery({ deferRequested: true, persistedState: {} }), true);
  assert.equal(shouldDeferDiscovery({ deferRequested: true, persistedState: { tokens: {} } }), true);
  assert.equal(shouldDeferDiscovery({ deferRequested: true, persistedState: { tokens: { core: 'abc' } } }), false);
  assert.equal(shouldDeferDiscovery({ deferRequested: false, persistedState: {} }), false);
  assert.equal(shouldDeferDiscovery({ deferRequested: true, persistedState: null }), true);
});

test('remembers the name each Core gives before the extension is enabled', () => {
  const { trackCoreNames } = require('../lib/discovery');
  const sent = [];
  const closers = [];
  const roon = {
    ws_connect({ onclose }) {
      closers.push(onclose);
      return { send_request(name, cb) { sent.push(name); cb({ name: 'Success' }, { display_name: 'Studio Mac' }); } };
    },
  };
  let closed = false;
  const names = trackCoreNames(roon);
  const moo = roon.ws_connect({ onclose: () => { closed = true; } });
  let answered = null;
  moo.send_request('com.roonlabs.registry:1/info', (msg, body) => { answered = body.display_name; });
  assert.equal(answered, 'Studio Mac');
  assert.deepEqual([...names.values()], ['Studio Mac']);
  closers[0]();
  assert.equal(closed, true);
  assert.equal(names.size, 0);
});
