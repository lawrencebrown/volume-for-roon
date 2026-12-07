'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { SEARCH_HINT_MS, roonNotFound, trackCoreConnections } = require('../lib/discovery');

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

test('waits to search only on a fresh install that asked to wait', () => {
  const { shouldDeferDiscovery } = require('../lib/discovery');
  assert.equal(shouldDeferDiscovery({ deferRequested: true, persistedState: {} }), true);
  assert.equal(shouldDeferDiscovery({ deferRequested: true, persistedState: { tokens: {} } }), true);
  assert.equal(shouldDeferDiscovery({ deferRequested: true, persistedState: { tokens: { core: 'abc' } } }), false);
  assert.equal(shouldDeferDiscovery({ deferRequested: false, persistedState: {} }), false);
  assert.equal(shouldDeferDiscovery({ deferRequested: true, persistedState: null }), true);
});

// A stand-in for node-roon-api: ws_connect returns a moo whose transport the
// test opens or fails, as the websocket would.
function fakeRoon() {
  const roon = {
    _sood_conns: {},
    ws_connect({ onclose }) {
      const transport = {
        host: '192.168.1.20', port: 9330, opened: false,
        onopen() {},
        close() { if (this.opened && onclose) onclose(); },
      };
      return {
        transport,
        send_request(name, cb) { cb({ name: 'Success' }, { display_name: 'Studio Mac' }); },
      };
    },
  };
  const open = (moo) => { moo.transport.opened = true; moo.transport.onopen(); };
  return { roon, open };
}

test('remembers the name each Core gives before the extension is enabled', () => {
  const { roon, open } = fakeRoon();
  const tracked = trackCoreConnections(roon);
  const moo = roon.ws_connect({});
  roon._sood_conns.core = moo;
  open(moo);
  let answered = null;
  moo.send_request('com.roonlabs.registry:1/info', (msg, body) => { answered = body.display_name; });
  assert.equal(answered, 'Studio Mac');
  assert.deepEqual([...tracked.names.values()], ['Studio Mac']);
  assert.equal(tracked.open.size, 1);
  moo.transport.close();
  assert.equal(tracked.names.size, 0);
  assert.equal(tracked.open.size, 0);
});

test('counts a Core as found only once its connection opens', () => {
  const { roon, open } = fakeRoon();
  const tracked = trackCoreConnections(roon);
  const moo = roon.ws_connect({});
  roon._sood_conns.core = moo;
  assert.equal(tracked.open.size, 0);
  open(moo);
  assert.equal(tracked.open.size, 1);
});

test('forgets a connection that fails before opening, so discovery tries again', () => {
  const { roon } = fakeRoon();
  const lines = [];
  trackCoreConnections(roon, { log: (line) => lines.push(line) });
  const first = roon.ws_connect({});
  roon._sood_conns.core = first;
  first.transport.close();
  assert.deepEqual(roon._sood_conns, {});
  assert.deepEqual(lines, ['[roon] could not connect to Roon at 192.168.1.20:9330; trying again']);
  // A second failure to the same place is not logged again.
  const second = roon.ws_connect({});
  roon._sood_conns.core = second;
  second.transport.close();
  assert.equal(lines.length, 1);
});
