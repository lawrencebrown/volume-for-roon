'use strict';

function numberOrNull(value) {
  const number = Number(value);
  return Number.isFinite(number) ? number : null;
}

function predictedVolume(volume, stepCount) {
  const current = numberOrNull(volume?.value);
  if (current === null || volume?.type === 'incremental') return null;
  const nativeStep = numberOrNull(volume?.step) ?? 1;
  const minimum = numberOrNull(volume?.min);
  const maximum = numberOrNull(volume?.max);
  let next = current + (stepCount * nativeStep);
  if (minimum !== null) next = Math.max(minimum, next);
  if (maximum !== null) next = Math.min(maximum, next);
  return next;
}

function relativeVolumeChange(volume, direction, configuredSteps) {
  if (volume?.type === 'incremental') {
    return { how: 'relative', value: direction < 0 ? -1 : 1, predicted: null };
  }
  const steps = Math.max(1, Number(configuredSteps) || 1);
  const stepCount = (direction < 0 ? -1 : 1) * steps;
  return { how: 'relative_step', value: stepCount, predicted: predictedVolume(volume, stepCount) };
}

module.exports = { numberOrNull, predictedVolume, relativeVolumeChange };
