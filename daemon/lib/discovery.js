'use strict';

// How long to search before suggesting that the network or macOS Local
// Network permission is blocking Roon discovery.
const SEARCH_HINT_MS = 15000;

function roonNotFound({ paired, connectedCores, unpairedSince, now = Date.now() }) {
  return !paired
    && connectedCores === 0
    && unpairedSince !== null
    && now - unpairedSince > SEARCH_HINT_MS;
}

// node-roon-api keeps one connection per discovered core. It has no public
// "found" callback when pairing is used, so read the count defensively.
function connectedCoreCount(roon) {
  const connections = roon && roon._sood_conns;
  return connections && typeof connections === 'object' ? Object.keys(connections).length : 0;
}

module.exports = { SEARCH_HINT_MS, connectedCoreCount, roonNotFound };
