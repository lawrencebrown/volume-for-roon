'use strict';

const crypto = require('crypto');

function safeTokenEqual(expected, supplied) {
  if (typeof expected !== 'string' || typeof supplied !== 'string') return false;
  const expectedBuffer = Buffer.from(expected);
  const suppliedBuffer = Buffer.from(supplied);
  return expectedBuffer.length === suppliedBuffer.length
    && crypto.timingSafeEqual(expectedBuffer, suppliedBuffer);
}

// Reject requests whose Host is not loopback. This blocks DNS rebinding, where a
// web page points its own domain at 127.0.0.1 to read local responses.
function isLoopbackHost(hostHeader) {
  if (typeof hostHeader !== 'string') return false;
  const hostname = hostHeader.replace(/:\d+$/, '').toLowerCase();
  return hostname === '127.0.0.1' || hostname === 'localhost';
}

function isAuthorizedRequest(req, token) {
  if (!isLoopbackHost(req.headers.host)) return false;
  return req.method !== 'POST' || safeTokenEqual(token, req.headers['x-roon-volume-token']);
}

module.exports = { isAuthorizedRequest, isLoopbackHost, safeTokenEqual };
