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

// A fresh install waits for the setup window before it searches, so macOS
// asks for Local Network access only after the app has explained why. Once
// a Core has ever been paired, the search starts straight away as before.
function shouldDeferDiscovery({ deferRequested, persistedState }) {
  const tokens = persistedState && persistedState.tokens;
  const hasPaired = !!tokens && typeof tokens === 'object' && Object.keys(tokens).length > 0;
  return !!deferRequested && !hasPaired;
}

// Roon answers each new connection with its name before the extension is
// enabled. node-roon-api drops that answer, so keep the name per connection.
function trackCoreNames(roon, names = new Map()) {
  const connect = roon.ws_connect.bind(roon);
  roon.ws_connect = function (options) {
    let moo = null;
    const onclose = options && options.onclose;
    moo = connect({
      ...options,
      onclose: () => {
        if (moo) names.delete(moo);
        if (onclose) onclose();
      },
    });
    const send = moo.send_request.bind(moo);
    moo.send_request = function (name, ...args) {
      const callback = args[args.length - 1];
      if (name === 'com.roonlabs.registry:1/info' && typeof callback === 'function') {
        args[args.length - 1] = (msg, body) => {
          if (msg && body && typeof body.display_name === 'string') names.set(moo, body.display_name);
          callback(msg, body);
        };
      }
      return send(name, ...args);
    };
    return moo;
  };
  return names;
}

module.exports = { SEARCH_HINT_MS, connectedCoreCount, roonNotFound, shouldDeferDiscovery, trackCoreNames };
