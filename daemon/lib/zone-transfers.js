'use strict';

function zoneKey(zone) {
  if (typeof zone === 'string') return zone;
  return zone?.zone_id || zone?.display_name || '';
}

function nowPlayingSignature(zone) {
  const nowPlaying = zone?.now_playing;
  if (!nowPlaying) return '';

  const track = nowPlaying.three_line?.line1 || nowPlaying.two_line?.line1 || '';
  const artist = nowPlaying.three_line?.line2 || nowPlaying.two_line?.line2 || '';
  const imageKey = nowPlaying.image_key || '';
  if (!track && !artist && !imageKey) return '';
  return [track, artist, imageKey].map(value => value.trim().toLowerCase()).join('\u0000');
}

function transferredZoneKeys(previousZones, changedZones = [], addedZones = [], removedZones = []) {
  const starts = [...changedZones, ...addedZones].filter(zone => {
    const previous = previousZones.get(zoneKey(zone));
    return zone.state === 'playing' && previous?.state !== 'playing';
  });

  const stops = changedZones.flatMap(zone => {
    const previous = previousZones.get(zoneKey(zone));
    if (previous?.state !== 'playing' || zone.state === 'playing') return [];
    return [{
      key: zoneKey(zone),
      signature: nowPlayingSignature(zone) || nowPlayingSignature(previous),
    }];
  });

  for (const removed of removedZones) {
    const previous = previousZones.get(zoneKey(removed));
    if (previous?.state === 'playing') {
      stops.push({ key: zoneKey(previous), signature: nowPlayingSignature(previous) });
    }
  }

  const startedSignatures = new Set(starts.map(nowPlayingSignature).filter(Boolean));
  return stops
    .filter(stop => stop.signature && startedSignatures.has(stop.signature))
    .map(stop => stop.key)
    .filter(Boolean);
}

module.exports = { nowPlayingSignature, transferredZoneKeys, zoneKey };
