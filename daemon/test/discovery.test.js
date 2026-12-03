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
