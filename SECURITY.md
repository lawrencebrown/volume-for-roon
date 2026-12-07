# Security

Please report security issues privately through GitHub's **Report a vulnerability** button on the Security tab, not in a public issue.

Volume for Roon runs a playback service on `127.0.0.1:7878`, reachable only from this Mac. It rejects other `Host` names, so web pages cannot reach it through DNS rebinding. Every request needs a private token, except `GET /health`, which only says whether the service is running and its version.

The token, Roon pairing data and settings live in `~/Library/Application Support/RoonVolume`, readable only by you. Apps running under your account can read that folder, as they can your other files.
