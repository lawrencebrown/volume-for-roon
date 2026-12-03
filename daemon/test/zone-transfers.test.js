'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { transferredZoneKeys, zoneKey } = require('../lib/zone-transfers');

function zone(zoneId, state, track = "Strider's World", artist = 'Omar-S') {
  return {
    zone_id: zoneId,
    state,
    now_playing: {
      image_key: 'album-art',
      three_line: { line1: track, line2: artist },
    },
  };
}

test('detects playback moved from one zone to another in one Roon update', () => {
  const previous = new Map([
    ['macbook', zone('macbook', 'playing')],
    ['kef', zone('kef', 'paused')],
  ]);

  assert.deepEqual(
    transferredZoneKeys(previous, [zone('macbook', 'paused'), zone('kef', 'playing')]),
    ['macbook']
  );
});

test('keeps two zones when both continue to play', () => {
  const previous = new Map([
    ['macbook', zone('macbook', 'playing', 'First Track')],
    ['kef', zone('kef', 'playing', 'Second Track')],
  ]);

  assert.deepEqual(
    transferredZoneKeys(previous, [zone('macbook', 'playing', 'First Track'), zone('kef', 'playing', 'Second Track')]),
    []
  );
});

test('does not treat unrelated stop and start changes as a transfer', () => {
  const previous = new Map([
    ['macbook', zone('macbook', 'playing', 'First Track')],
    ['kef', zone('kef', 'paused', 'Second Track')],
  ]);

  assert.deepEqual(
    transferredZoneKeys(previous, [zone('macbook', 'paused', 'First Track'), zone('kef', 'playing', 'Second Track')]),
    []
  );
});

test('uses the earlier now-playing data when the stopped update omits it', () => {
  const previous = new Map([['macbook', zone('macbook', 'playing')]]);
  assert.deepEqual(
    transferredZoneKeys(previous, [{ zone_id: 'macbook', state: 'paused' }], [zone('kef', 'playing')]),
    ['macbook']
  );
});

test('accepts zone IDs from zones_removed events', () => {
  assert.equal(zoneKey('macbook'), 'macbook');
  const previous = new Map([['macbook', zone('macbook', 'playing')]]);
  assert.deepEqual(
    transferredZoneKeys(previous, [], [zone('kef', 'playing')], ['macbook']),
    ['macbook']
  );
});
