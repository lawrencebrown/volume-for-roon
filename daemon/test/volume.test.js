'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { numberOrNull, predictedVolume, relativeVolumeChange, volumeOutputs, eachOutput } = require('../lib/volume');

test('keeps floating-point Roon volume values', () => {
  assert.equal(numberOrNull(-50.5), -50.5);
  assert.equal(numberOrNull(undefined), null);
});

test('uses native steps and clamps to output limits', () => {
  const volume = { type: 'db', min: -80, max: 0, value: -1, step: 0.5 };
  assert.deepEqual(relativeVolumeChange(volume, 1, 5), {
    how: 'relative_step',
    value: 5,
    predicted: 0,
  });
  assert.equal(predictedVolume(volume, -2), -2);
});

test('uses one relative unit for incremental outputs', () => {
  assert.deepEqual(relativeVolumeChange({ type: 'incremental' }, -1, 5), {
    how: 'relative',
    value: -1,
    predicted: null,
  });
});

test('volumeOutputs keeps every grouped output that has a volume control', () => {
  const zone = { outputs: [{ output_id: 'a', volume: { value: 10 } }, { output_id: 'b' }, { output_id: 'c', volume: { value: 20 } }] };
  assert.deepEqual(volumeOutputs(zone).map(output => output.output_id), ['a', 'c']);
  assert.deepEqual(volumeOutputs(null), []);
});

test('eachOutput calls back once after every output, with the first error', () => {
  const calls = [];
  let result;
  eachOutput([{ id: 1 }, { id: 2 }], (output, done) => { calls.push(output.id); done(output.id === 2 ? 'failed' : null); },
    err => { result = err; });
  assert.deepEqual(calls, [1, 2]);
  assert.equal(result, 'failed');
  eachOutput([], () => {}, err => { result = err; });
  assert.ok(result);
});
