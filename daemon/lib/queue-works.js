'use strict';

const { plainBrowseText } = require('./browse-text');
const { foldText } = require('./library-search');

// Roon queues a multi-part work, such as a symphony or some soundtracks, as
// one item with the work's name and full length. Its tracks are not in the
// queue at all, so while such a work plays they come from its album instead.

const sameText = (a, b) => normalized(a) === normalized(b);

function normalized(text) {
  return foldText(text).replace(/\s+/g, ' ').trim();
}

// The first queue item is what is playing. It is a work when it has another
// name and is longer than the track, on the same album. Just after a track
// change the queue can still start with the last song; then the new one
// follows it in the queue, which a work's own tracks never do.
function isPlayingWork(items, playing) {
  const first = items[0];
  if (!first || !playing?.track || !first.track || !playing.album) return false;
  if (sameText(first.track, playing.track) || !sameText(first.album, playing.album)) return false;
  if (!(first.length > playing.length)) return false;
  return !items.slice(1).some(item => sameText(item.track, playing.track));
}

// Seconds of the work left after the track that is playing, or null.
function workSecondsLeft(items, playing, queueSecondsLeft) {
  if (![queueSecondsLeft, playing.length, playing.seek].every(Number.isFinite)) return null;
  const others = items.slice(1).map(item => item.length);
  if (!others.every(Number.isFinite)) return null;
  const left = queueSecondsLeft - (playing.length - playing.seek) - others.reduce((sum, length) => sum + length, 0);
  return Math.max(0, Math.round(left));
}

// An album's songs from Roon's browse list, where titles are numbered:
// "14. Imagining Buffalo", or by disc and song without the full stop:
// "2-14 Imagining Buffalo". Other rows, such as Play Album, are not.
function albumTracks(browseItems) {
  return browseItems.flatMap(item => {
    const match = /^(?:\d+(?:-\d+)?\.|\d+-\d+)\s+(.+)$/.exec(plainBrowseText(item?.title));
    return match ? [{ track: match[1], artist: plainBrowseText(item.subtitle) }] : [];
  });
}

// The place of the playing track on its album, or -1 when it is not there
// or its name is not enough to tell.
function trackPosition(tracks, title) {
  const matches = tracks.flatMap((item, index) => (sameText(item.track, title) ? [index] : []));
  return matches.length === 1 ? matches[0] : -1;
}

function belongsToWork(track, work) {
  const title = normalized(track);
  const name = normalized(work);
  return title.startsWith(name) && /^\s*[:,–—-]/.test(title.slice(name.length));
}

// The work's songs still to come, or null when they cannot be told apart
// from the rest of the album.
function upcomingWorkTracks(tracks, items, playing) {
  const [work, ...others] = items;
  const position = trackPosition(tracks, playing.track);
  if (position < 0) return null;
  let upcoming = tracks.map((item, index) => ({ ...item, number: index + 1 })).slice(position + 1);
  if (belongsToWork(tracks[position].track, work.track)) {
    // Classical albums name the work before each movement.
    const end = upcoming.findIndex(item => !belongsToWork(item.track, work.track));
    return end < 0 ? upcoming : upcoming.slice(0, end);
  }
  const next = others.find(item => sameText(item.album, work.album));
  if (next) {
    // The album goes on in the queue, so the work ends where that starts.
    const end = upcoming.findIndex(item => sameText(item.track, next.track));
    if (end < 0) return null;
    upcoming = upcoming.slice(0, end);
  }
  return upcoming;
}

// The queue with the playing work swapped for the track that is playing and
// what is left of the work. Songs inside a work cannot be played from the
// queue; `work` marks them. Their IDs are negative, clear of Roon's own.
function expandPlayingWork(items, playing, queueSecondsLeft, tracks) {
  const [work, ...others] = items;
  const left = workSecondsLeft(items, playing, queueSecondsLeft);
  let rest = tracks ? upcomingWorkTracks(tracks, items, playing) : null;
  // Time left with no songs to fill it means the match was wrong.
  if (rest && rest.length === 0 && left > 15) rest = null;
  const songs = rest
    ? rest.map(item => ({
      id: -item.number, track: item.track, artist: item.artist, image_key: work.image_key, length: null, work: work.track,
    }))
    : left === null || left > 15
      ? [{ id: -1000, track: `Rest of ${work.track}`, artist: work.artist, image_key: work.image_key, length: left, work: work.track }]
      : [];
  return {
    items: [{ ...work, track: playing.track }, ...songs, ...others],
    seconds: left === null ? null : left + others.reduce((sum, item) => sum + item.length, 0),
  };
}

// Searches that find the album. Roon's search does poorly with the likes of
// "(Original Motion Picture Soundtrack)", so leave out what is in brackets.
function albumSearches(album, artist) {
  const name = album.replace(/\s*[([].*$/, '').trim() || album;
  const lead = String(artist || '').split(/ \/ |, /)[0].trim();
  return [...new Set([lead ? `${name} ${lead}` : name, name])];
}

module.exports = { albumSearches, albumTracks, expandPlayingWork, isPlayingWork, sameText, trackPosition };
