# Security

Please report security issues privately through GitHub's **Report a vulnerability** button on the Security tab, not in a public issue.

Volume for Roon runs a playback service on `127.0.0.1:7878`. It accepts requests only from this Mac, rejects other `Host` names, and requires a private token for every change. The token, Roon pairing data and settings live in `~/Library/Application Support/RoonVolume`.
