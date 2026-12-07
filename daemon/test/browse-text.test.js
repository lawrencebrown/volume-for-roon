'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { plainBrowseText } = require('../lib/browse-text');

test('plainBrowseText keeps the names from Roon link markup', () => {
  assert.equal(plainBrowseText('[[31354|Max Richter]]'), 'Max Richter');
  assert.equal(plainBrowseText('[[1|Björk]] and [[22|Arca]]'), 'Björk and Arca');
  assert.equal(plainBrowseText('Radiohead'), 'Radiohead');
  assert.equal(plainBrowseText(null), '');
});
