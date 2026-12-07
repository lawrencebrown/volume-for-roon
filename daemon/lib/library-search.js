'use strict';

// Lowercase, without accents, so "bjork" finds "Björk".
function foldText(text) {
  return String(text || '').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase();
}

// Lower is better: the name starts with the query, a word in it does, it
// contains it, or (albums only) the artist matches.
function matchRank(item, words, includeSubtitle) {
  const title = foldText(item.title);
  const subtitle = includeSubtitle ? foldText(item.subtitle) : '';
  const haystack = `${title} ${subtitle}`;
  if (!words.every(word => haystack.includes(word))) return null;
  const phrase = words.join(' ');
  if (title.startsWith(phrase)) return 0;
  if (title.includes(` ${phrase}`)) return 1;
  if (title.includes(phrase)) return 2;
  return 3;
}

function rankedMatches(items, query, limit, includeSubtitle) {
  const words = foldText(query).split(/\s+/).filter(Boolean);
  if (words.length === 0) return [];
  return items
    .map((item, order) => ({ item, order, rank: matchRank(item, words, includeSubtitle) }))
    .filter(match => match.rank !== null)
    .sort((a, b) => a.rank - b.rank || a.order - b.order)
    .slice(0, limit)
    .map(match => match.item);
}

// Searches the cached library lists. Albums also match on their artist.
function searchLibraryIndex(index, query, { artists = 3, albums = 8 } = {}) {
  const sections = [
    { title: 'Artists', items: rankedMatches(index.artists || [], query, artists, false) },
    { title: 'Albums', items: rankedMatches(index.albums || [], query, albums, true) },
  ];
  return sections.filter(section => section.items.length > 0);
}

module.exports = { foldText, searchLibraryIndex };
