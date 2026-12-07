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

// A fresh install waits for the setup window before it searches, so macOS
// asks for Local Network access only after the app has explained why. Once
// a Core has ever been paired, the search starts straight away as before.
function shouldDeferDiscovery({ deferRequested, persistedState }) {
  const tokens = persistedState && persistedState.tokens;
  const hasPaired = !!tokens && typeof tokens === 'object' && Object.keys(tokens).length > 0;
  return !!deferRequested && !hasPaired;
}

// Follows node-roon-api's connections to each Core it discovers.
//
// - names: the name each Core gives before the extension is enabled, which
//   node-roon-api drops.
// - open: connections that actually opened. node-roon-api records a Core as
//   soon as it starts connecting, so only these count as found.
//
// node-roon-api also never forgets a connection that fails before it opens,
// and ignores that Core from then on. Forget it here so the next discovery
// reply (every 10 seconds) connects again.
function trackCoreConnections(roon, { log = () => {} } = {}) {
  const names = new Map();
  const open = new Set();
  const reported = new Set();
  const connect = roon.ws_connect.bind(roon);

  function forget(moo, transport) {
    const connections = roon._sood_conns;
    if (!connections || typeof connections !== 'object') return;
    for (const [id, connection] of Object.entries(connections)) {
      if (connection !== moo) continue;
      delete connections[id];
      const where = `${transport.host}:${transport.port}`;
      if (!reported.has(where)) {
        reported.add(where);
        log(`[roon] could not connect to Roon at ${where}; trying again`);
      }
    }
  }

  roon.ws_connect = function (options) {
    let moo = null;
    const onclose = options && options.onclose;
    moo = connect({
      ...options,
      onclose: () => {
        if (moo) {
          names.delete(moo);
          open.delete(moo);
        }
        if (onclose) onclose();
      },
    });

    const transport = moo.transport;
    if (transport) {
      const onopen = transport.onopen;
      transport.onopen = function (...args) {
        open.add(moo);
        reported.delete(`${transport.host}:${transport.port}`);
        return onopen && onopen.apply(this, args);
      };
      const close = transport.close;
      if (typeof close === 'function') {
        transport.close = function (...args) {
          const result = close.apply(this, args);
          if (!open.has(moo)) forget(moo, transport);
          return result;
        };
      }
    }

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
  return { names, open };
}

module.exports = { SEARCH_HINT_MS, roonNotFound, shouldDeferDiscovery, trackCoreConnections };
