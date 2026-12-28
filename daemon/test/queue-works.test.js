'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { albumSearches, albumTracks, expandPlayingWork, isPlayingWork } = require('../lib/queue-works');

const ALBUM = 'The Revenant (Original Motion Picture Soundtrack)';
const work = { id: 7, track: 'The Revenant', artist: 'Ryūichi Sakamoto', album: ALBUM, image_key: 'art', length: 4239 };
const playing = { track: 'Looking for Glass', album: ALBUM, length: 171, seek: 71 };
const song = (id, track, album, length = 200) => ({ id, track, artist: 'A', album, image_key: null, length });
const tracks = albumTracks([
  { title: 'Play Album' },
  { title: '1. The Revenant Main Theme', subtitle: '[[1|Alva Noto]]' },
  { title: '2. Looking For Glass', subtitle: '' },
  { title: '3. Cat & Mouse', subtitle: '[[1|Alva Noto]], [[2|Bryce Dessner]]' },
  { title: '4. 7 Seconds', subtitle: '' },
]);
const names = result => result.items.map(item => item.track);

test('album rows lose their number, links and the play row', () => {
  assert.deepEqual(tracks.map(item => item.track), ['The Revenant Main Theme', 'Looking For Glass', 'Cat & Mouse', '7 Seconds']);
  assert.equal(tracks[2].artist, 'Alva Noto, Bryce Dessner');
  assert.deepEqual(albumTracks([{ title: '1-2. Aria' }]).map(item => item.track), ['Aria']);
  // Albums of several discs, as Roon lists them.
  assert.deepEqual(albumTracks([
    { title: 'Play Album' }, { title: '1-1 Bigmouth' }, { title: '2-10 1-800-273-8255' }, { title: '0-15 7 Seconds' },
  ]).map(item => item.track), ['Bigmouth', '1-800-273-8255', '7 Seconds']);
  assert.deepEqual(albumTracks([{ title: '1-800-273-8255' }, { title: '99 Problems' }]), []);
});

test('only a longer item with another name on the same album is a work', () => {
  assert.equal(isPlayingWork([work], playing), true);
  assert.equal(isPlayingWork([song(1, 'Looking for Glass', ALBUM, 171)], playing), false);
  assert.equal(isPlayingWork([{ ...work, album: 'Other' }], playing), false);
  assert.equal(isPlayingWork([], playing), false);
  assert.equal(isPlayingWork([work], { track: 'Radio', album: '' }), false);
  // Just after a track change, the queue still starts with the last song.
  assert.equal(isPlayingWork([song(1, 'Before', ALBUM, 300), song(2, 'Looking for Glass', ALBUM)], playing), false);
});

test('a playing work becomes its songs still to come', () => {
  const result = expandPlayingWork([work, song(8, 'After', 'Other')], playing, 700, tracks);
  assert.deepEqual(names(result), ['Looking for Glass', 'Cat & Mouse', '7 Seconds', 'After']);
  assert.deepEqual(result.items.map(item => item.id), [7, -3, -4, 8]);
  assert.equal(result.items[1].work, 'The Revenant');
  assert.equal(result.items[3].work, undefined);
  assert.equal(result.seconds, 600);
});

test('the work ends where the album goes on in the queue', () => {
  const queue = [work, song(8, '7 Seconds', ALBUM)];
  assert.deepEqual(names(expandPlayingWork(queue, playing, 700, tracks)), ['Looking for Glass', 'Cat & Mouse', '7 Seconds']);
  // Another work on the album has no track to stop at, so nothing is guessed.
  const unclear = expandPlayingWork([work, song(8, 'Suite', ALBUM)], playing, 700, tracks);
  assert.deepEqual(names(unclear), ['Looking for Glass', 'Rest of The Revenant', 'Suite']);
});

test('movements stop at the next work on a classical album', () => {
  const album = albumTracks(['1. Sonata No. 1: I. Allegro', '2. Sonata No. 1: II. Largo', '3. Sonata No. 2: I. Presto'].map(title => ({ title })));
  const result = expandPlayingWork([{ ...work, track: 'Sonata No. 1' }], { ...playing, track: 'Sonata No. 1: I. Allegro' }, 500, album);
  assert.deepEqual(names(result), ['Sonata No. 1: I. Allegro', 'Sonata No. 1: II. Largo']);
});

test('without the album, the rest of the work shows its real time left', () => {
  const result = expandPlayingWork([work], playing, 700, null);
  assert.equal(result.items[1].track, 'Rest of The Revenant');
  assert.equal(result.items[1].length, 600);
  assert.deepEqual(names(expandPlayingWork([work], playing, 101, null)), ['Looking for Glass']);
  // Unknown time left is never shown as the work's full length.
  assert.equal(expandPlayingWork([work], playing, undefined, null).items[1].length, null);
});

test('a repeated track name is not guessed at', () => {
  const twice = albumTracks([{ title: '1. Looking for Glass' }, { title: '2. B' }, { title: '3. Looking for Glass' }]);
  assert.equal(expandPlayingWork([work], playing, 700, twice).items[1].track, 'Rest of The Revenant');
});

test('album searches leave out the bracketed part', () => {
  assert.deepEqual(albumSearches(ALBUM, 'Ryūichi Sakamoto / Alva Noto'), ['The Revenant Ryūichi Sakamoto', 'The Revenant']);
  assert.deepEqual(albumSearches('(What’s the Story)', ''), ['(What’s the Story)']);
});
