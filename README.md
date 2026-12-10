# Volume for Roon

Control Roon from your Mac menu bar. See what's playing in each zone, change the volume, mute, pause, or move the music to another room. Search your Roon library and play an artist, album, track or playlist, or start a random album.

**[Download for Mac](https://volume-for-roon.lawrencebrown.eu)** · [Latest release](https://github.com/lawrencebrown/volume-for-roon/releases/latest) · macOS 13.5 or later, Apple silicon and Intel, notarized by Apple

<img src="docs/menu.png" width="300" alt="The Volume for Roon menu: a zone with its track, volume buttons with the volume between them, mute, pause and transfer, then Open Roon, Library, Random Album and Settings.">

Volume for Roon is an independent app and is not affiliated with or endorsed by Roon Labs. It uses the [Roon extension API](https://github.com/RoonLabs/node-roon-api). You need Roon Server running on your local network.

## Install

1. Open the disk image and drag **Volume for Roon** to **Applications**.
2. Open the app. A setup window finds Roon, asks you to enable the extension in Roon (**Settings → Extensions**) and to choose a zone. Allow local network access when macOS asks.
3. Click **R** in the menu bar. Turn on **Open at login** in Settings if you want it to start when you sign in.

From version 1.7.0 the app offers new versions itself: a dot appears on **R** and the menu shows **Update available**. Choose **View Update…** to read what's new and install it. Your Roon pairing and settings are kept. For 1.6.0 and earlier, download the new version and replace the old app.

If the app can't find Roon, check that Roon Server is running on the same network. Then open **System Settings → Privacy & Security → Local Network**, turn on **Volume for Roon**, and quit and reopen the app. macOS applies this setting only when an app starts.

If you can't see **R**, the menu bar may be full, or an app such as Ice or Bartender may be hiding it. Open Volume for Roon again from Applications for help.

## Use the menu

- **Volume:** − and + change the volume by the step set in Settings. The speaker mutes.
- **Move the music:** click the arrows beside the controls to list the zones, then choose one. If that zone is playing, choose it again to confirm. Moving the music can replace that zone's queue.
- **Library…** lists your playlists. Type to search your artists, albums and tracks. The arrow keys move through the results, Return plays, and Escape clears the search, then closes the menu. A click plays in the zone you're controlling; hover a row and click **⋯** to choose another zone.
- **Random Album…** plays an album picked at random from your library. With more than one zone, it lists them so you can choose where.
- **Keyboard shortcuts:** set shortcuts in Settings for play or pause, previous, next, volume and mute. They work in any app, on the zone where music last started, or else your default zone. After a shortcut pauses a zone, pressing it again resumes that zone.
- **Choose which zones show:** right-click a zone to hide it until it plays, or to show it always, only when playing, or never. Settings → Zones to Show has the same choices.
- **Hide quiet zones:** after a zone stops, a Hide button appears over its artwork. In Settings you choose how soon, and whether quiet zones hide on their own.
- **Settings:** the zone used when nothing is playing, the volume step, whether to show the volume number, mute button, previous and next, and Random Album, which zones show, whether the mini player shows on every desktop, keyboard shortcuts, whether search includes your streaming services, open at login, update checks, the setup guide, Check Connection, Copy Diagnostics, Restart and Quit.

## Privacy

Volume for Roon has no analytics. It talks to your Roon Server on your local network, and once a day it checks GitHub for a new version. The check sends no personal data; GitHub sees your IP address and the app's version, as with any download. Turn it off in **Settings → Updates**. Searches are run by Roon; with **Include streaming services** on, Roon also sends them to your streaming services.

The app keeps settings, pairing data and recent track information in `~/Library/Application Support/RoonVolume`, and a log in `~/Library/Logs/roon-volume.log`. Copy Diagnostics may include device and zone names; check it before you share it.

The app runs a small service on `127.0.0.1:7878` that only this Mac can reach. Every request to it needs a private token, so web pages and other people's accounts can't use it. See [SECURITY.md](SECURITY.md).

## Uninstall

Turn off **Open at login** in Settings, quit the app, and move it to the Trash. To remove everything, also delete `~/Library/Application Support/RoonVolume` and `~/Library/Logs/roon-volume.log`, and remove the extension in Roon under **Settings → Extensions**.

## Build from source

See [PROJECT_NOTES.md](PROJECT_NOTES.md) for building, testing and packaging. If you installed an earlier version with `install.sh`, follow its [migration steps](PROJECT_NOTES.md#move-from-a-source-installation) before installing the app.

## Licence

MIT. See [LICENSE](LICENSE). The app includes Node.js and Roon's extension libraries; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Roon is a trademark of Roon Labs LLC.
