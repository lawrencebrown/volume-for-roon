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

// Every request needs the private token, so a web page in the browser cannot
// read playback, run searches or fetch artwork. Only GET /health answers
// without it, and then with no more than whether the service is up.
function hasValidToken(req, token) {
  return safeTokenEqual(token, req.headers['x-roon-volume-token']);
}

function isPublicRequest(req) {
  return req.method === 'GET' && req.url.split('?')[0] === '/health';
}

function isAuthorizedRequest(req, token) {
  if (!isLoopbackHost(req.headers.host)) return false;
  return isPublicRequest(req) || hasValidToken(req, token);
}

// Decodes one path segment, or returns null for a malformed escape such as
// "%" instead of throwing.
function decodePathSegment(segment) {
  try {
    return decodeURIComponent(segment);
  } catch {
    return null;
  }
}

module.exports = { decodePathSegment, hasValidToken, isAuthorizedRequest, isLoopbackHost, safeTokenEqual };
