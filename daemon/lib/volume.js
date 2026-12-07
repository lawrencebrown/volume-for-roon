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

// Every output of a zone that has a volume control. A grouped zone has several,
// and they all follow a volume change, as they do in Roon itself.
function volumeOutputs(zone) {
  return (zone?.outputs || []).filter(output => output.volume);
}

// Runs one Roon request per output and calls back once, with the first error.
function eachOutput(outputs, run, callback) {
  if (outputs.length === 0) return callback('No output with a volume control');
  let pending = outputs.length;
  let firstError = null;
  outputs.forEach(output => run(output, err => {
    if (err && !firstError) firstError = err;
    pending -= 1;
    if (pending === 0) callback(firstError);
  }));
}

module.exports = { numberOrNull, predictedVolume, relativeVolumeChange, volumeOutputs, eachOutput };
