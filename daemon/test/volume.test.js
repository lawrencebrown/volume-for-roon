'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { numberOrNull, predictedVolume, relativeVolumeChange } = require('../lib/volume');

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
