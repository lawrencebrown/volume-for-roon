'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { foldText, searchLibraryIndex } = require('../lib/library-search');

const index = {
  artists: [
    { title: 'Björk', subtitle: '9 Albums', index: 0 },
    { title: 'Max Richter', subtitle: '2 Albums', index: 1 },
    { title: 'Richie Hawtin', subtitle: '1 Album', index: 2 },
  ],
  albums: [
    { title: 'Sleep', subtitle: 'Max Richter', index: 0 },
    { title: 'Homogenic', subtitle: 'Björk', index: 1 },
    { title: 'Recomposed by Max Richter: Vivaldi', subtitle: 'Daniel Hope', index: 2 },
    { title: 'Richard D. James Album', subtitle: 'Aphex Twin', index: 3 },
  ],
};

test('foldText ignores case and accents', () => {
  assert.equal(foldText('BJÖRK'), 'bjork');
});

test('names that start with the query come first, then word starts, then artists', () => {
  const [artists, albums] = searchLibraryIndex(index, 'rich');
  assert.deepEqual(artists.items.map(item => item.title), ['Richie Hawtin', 'Max Richter']);
  assert.deepEqual(albums.items.map(item => item.title),
    ['Richard D. James Album', 'Recomposed by Max Richter: Vivaldi', 'Sleep']);
});

test('every word must match, across the title and the album artist', () => {
  const sections = searchLibraryIndex(index, 'bjork homo');
  assert.deepEqual(sections.map(section => section.title), ['Albums']);
  assert.equal(sections[0].items[0].title, 'Homogenic');
});

test('limits each section and leaves out empty ones', () => {
  assert.equal(searchLibraryIndex(index, 'r', { artists: 1, albums: 2 })[0].items.length, 1);
  assert.deepEqual(searchLibraryIndex(index, 'zzz'), []);
});
