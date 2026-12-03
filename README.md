# Volume for Roon

Control Roon from the macOS menu bar. See the current track, change volume, pause playback, or move the queue to another room. You can also start a playlist or a random album.

Volume for Roon is an independent app and is not affiliated with or endorsed by Roon Labs. It uses the [Roon extension API](https://github.com/RoonLabs/node-roon-api). You need a working Roon Server on your local network.

## Install the Mac app

The disk image supports Apple silicon and Intel Macs with macOS 13.5 or later. It includes the playback service and its runtime.

1. Open the disk image and drag **Volume for Roon** to **Applications**.
2. Open the app from Applications. Allow local network access if macOS asks.
3. In Roon, open **Settings → Extensions**. Enable **Volume for Roon**.
4. Click **R** in the Mac menu bar. Open **Settings**, select a fallback zone and save.
5. Select **Open at login** if you want the app to start when you sign in.

If the menu says it can't find Roon, check that Roon Server is running on the same network. Then open **System Settings → Privacy & Security → Local Network**, turn on **Volume for Roon**, and quit and reopen the app. macOS applies this setting only when the app starts.

If you previously ran `install.sh`, follow the [migration steps](PROJECT_NOTES.md#move-from-a-source-installation) first.

## Use the menu

- Click the arrows beside the playback controls to see the outputs. Blue identifies the current output.
- Select another output to move the queue. If that output is playing, select it again to confirm. A transfer can replace the destination queue.
- Hold the pointer over a long track or artist name to read it.
- Open **Settings** to change the volume step, check the connection, restart or quit.

## Local data

The playback service connects to Roon over the local network. It listens on `127.0.0.1:7878`. Local software can read playback information, zone names and settings. Changes require a local token.

The app stores settings, pairing data and recent track information in `~/Library/Application Support/RoonVolume`. Keep this folder private. Check copied diagnostics for device names, file paths and listening information before you share them.

To remove the downloaded app, turn off **Open at login**, save, quit and move the app to the Trash. The data folder remains available for a later installation.

## Development

See the [build and installation guide](PROJECT_NOTES.md). The source installer uses a separate login service. The disk image runs the service with the app.

## Licence

MIT. See [LICENSE](LICENSE). Roon is a trademark of Roon Labs; this project is not affiliated with Roon Labs.
