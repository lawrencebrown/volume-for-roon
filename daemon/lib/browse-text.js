'use strict';

// Roon marks links in browse text as [[id|Name]]; keep the name.
function plainBrowseText(text) {
  return String(text || '').replace(/\[\[\d+\|([^\]]*)\]\]/g, '$1');
}

module.exports = { plainBrowseText };
