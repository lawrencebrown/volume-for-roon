'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { normalizedNowPlaying, twoLineTextDiffers } = require('../lib/now-playing');

test('a track keeps the same artist on two and three lines', () => {
  const nowPlaying = {
    image_key: 'art',
    two_line: { line1: 'Ready For The Floor', line2: 'Hot Chip' },
    three_line: { line1: 'Ready For The Floor', line2: 'Hot Chip', line3: 'Made in the Dark' },
  };
  assert.deepEqual(normalizedNowPlaying(nowPlaying), {
    track: 'Ready For The Floor',
    artist: 'Hot Chip',
    album: 'Made in the Dark',
    subtitle: 'Hot Chip',
    image_key: 'art',
  });
  assert.equal(twoLineTextDiffers(nowPlaying), false);
});

test('radio keeps Roon\'s two-line text for two-line views', () => {
  const nowPlaying = {
    image_key: 'station',
    two_line: { line1: 'Radio Swiss Jazz', line2: 'Philipp Rellstab Jazztet - Inga' },
    three_line: { line1: 'Radio Swiss Jazz', line2: 'Inga', line3: 'Philipp Rellstab Jazztet' },
  };
  const value = normalizedNowPlaying(nowPlaying);
  assert.equal(value.subtitle, 'Philipp Rellstab Jazztet - Inga');
  assert.equal(value.artist, 'Inga');
  assert.equal(value.album, 'Philipp Rellstab Jazztet');
  assert.equal(twoLineTextDiffers(nowPlaying), true);
});

test('falls back to the three-line text when there is no two-line text', () => {
  const value = normalizedNowPlaying({ three_line: { line1: 'Song', line2: 'Band' } });
  assert.equal(value.subtitle, 'Band');
  assert.equal(normalizedNowPlaying(null), null);
});
