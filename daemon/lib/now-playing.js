'use strict';

// Roon sends what is playing three ways: for one-, two- and three-line
// displays. Usually the two- and three-line texts agree: track, then artist,
// then album. Internet radio does not: the three-line text can split the song
// over two lines, which a two-line view then cuts short, while Roon's own
// two-line text is the station and "Artist - Song", as Roon's apps show it.
// So keep both: `artist` and `album` for three lines, `subtitle` for two.
function normalizedNowPlaying(nowPlaying) {
  if (!nowPlaying) return null;
  const value = {
    track: nowPlaying.three_line?.line1 || nowPlaying.two_line?.line1 || '',
    artist: nowPlaying.three_line?.line2 || nowPlaying.two_line?.line2 || '',
    album: nowPlaying.three_line?.line3 || '',
    subtitle: nowPlaying.two_line?.line2 || nowPlaying.three_line?.line2 || '',
    image_key: nowPlaying.image_key || null,
  };
  return value.track || value.artist || value.image_key ? value : null;
}

// True when Roon's two-line text says something the three-line text's first
// two lines do not, as for radio. Logged, so such streams can be checked.
function twoLineTextDiffers(nowPlaying) {
  const two = nowPlaying?.two_line;
  const three = nowPlaying?.three_line;
  if (!two || !three) return false;
  return (two.line1 || '') !== (three.line1 || '') || (two.line2 || '') !== (three.line2 || '');
}

module.exports = { normalizedNowPlaying, twoLineTextDiffers };
