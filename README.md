# Volume for Roon

Control Roon from your Mac menu bar. See what's playing in each zone, change the volume, mute, pause, or move the music to another room. Search your Roon library and play an artist, album, track or playlist, or start a random album.

**[Download for Mac](https://volume-for-roon.lawrencebrown.eu)** · [Latest release](https://github.com/lawrencebrown/volume-for-roon/releases/latest) · [What's new](CHANGELOG.md) · macOS 13.5 or later, Apple silicon and Intel, notarized by Apple

<img src="docs/menu.png" width="300" alt="The Volume for Roon menu: a zone with its track, volume buttons with the volume between them, mute, pause and transfer, then Open Roon, Library, Random Album and Settings.">

Volume for Roon is an independent app and is not affiliated with or endorsed by Roon Labs. It uses the [Roon extension API](https://github.com/RoonLabs/node-roon-api). You need Roon Server running on your local network.

## Install

1. Open the disk image and drag **Volume for Roon** to **Applications**.
2. Open the app. A setup window finds Roon, asks you to enable the extension in Roon (**Settings → Extensions**) and to choose a zone. Allow local network access when macOS asks.
3. Click **R** in the menu bar. Turn on **Open at login** in Settings if you want it to start when you sign in.

If you use [Homebrew](https://brew.sh), you can install it with a cask that Bart Verhoeven maintains in [his tap](https://github.com/Nepherte/homebrew-roon):

```bash
brew install --cask nepherte/roon/volume-for-roon
```

The app then updates itself as usual.

## Updates

From version 1.7.0 the app checks for new versions once a day. When one is ready, a dot appears on **R** and the menu shows **View Update…**. Choose it to read what's new, then install; the app restarts with your Roon pairing and settings kept. Nothing opens on its own. Check now or turn checking off in **Settings → Updates**.

Every version's notes are in [CHANGELOG.md](CHANGELOG.md). For 1.6.0 and earlier, download the new version and replace the old app.

## If something's wrong

If the app can't find Roon, check that Roon Server is running on the same network. Then open **System Settings → Privacy & Security → Local Network**, turn on **Volume for Roon**, and quit and reopen the app. macOS applies this setting only when an app starts.

If you can't see **R**, the menu bar may be full, or an app such as Ice or Bartender may be hiding it. Open Volume for Roon again from Applications for help.

## Use the menu

- **Volume:** − and + change the volume by the step set in Settings. The speaker mutes.
- **Move the music:** click the arrows beside the controls to list the zones, then choose one. If that zone is playing, choose it again to confirm. Moving the music can replace that zone's queue.
- **Copy a link to the song:** right-click a zone and choose **Copy Song Link**. The link opens a [MusicLink](https://musiclink.one) page with buttons for TIDAL, Qobuz, Spotify, Apple Music and more. If the song isn't found for certain, nothing is copied.
- **Library…** lists your playlists. Type to search your artists, albums and tracks. The arrow keys move through the results, Return plays, and Escape clears the search, then closes the menu. A click plays in the zone you're controlling. To play somewhere else, hover a row and click the speaker arrow at its end, or press **Option-Return**, then choose a zone; **Back** returns to the list.
- **Random Album…** plays an album picked at random from your library. With more than one zone, it lists them so you can choose where.
- **Keyboard shortcuts:** set shortcuts in Settings for play or pause, previous, next, volume and mute. They work in any app, on the zone where music last started, or else your default zone. After a shortcut pauses a zone, pressing it again resumes that zone.
- **Choose which zones show:** right-click a zone to hide it until it plays, or to show it always, only when playing, or never. Settings → Zones to Show has the same choices.
- **Hide quiet zones:** after a zone stops, a Hide button appears over its artwork. In Settings you choose how soon, and whether quiet zones hide on their own.
- **Settings:** opened from the menu, it appears beside the menu and leaves it open, so you see each change as you make it. It has the zone used when nothing is playing, the volume step, whether to show the volume number, mute button, previous and next, and Random Album, which zones show, whether the mini player shows on every desktop, keyboard shortcuts, whether search includes your streaming services, open at login, update checks, the setup guide, Check Connection, Copy Diagnostics, Restart and Quit.

## Mini player

Choose **Show Mini Player** in the menu for a small window that stays above your other windows. It shows one zone's artwork, track and artist, with the same controls as the menu. Drag it anywhere, and drag its edge to change its shape:

- **Strip:** short and wide, with the artwork at the left, like a menu row.
- **Artwork:** a square of artwork, with the details and controls over it when you hover.
- **Large:** artwork the full width, with the details and controls below it.
- **Up Next:** pull it down further to see the zone's queue. Click a song to play from it.

To copy a link to the song, move the pointer over the mini player and click the link button at the top right of the artwork.

Swipe sideways with two fingers to move between zones, or click the zone's name to choose one. Esc or Command-W closes it. By default it shows on every desktop; turn off **Show on all desktops** in **Settings → Mini Player** to keep it on one.

## Feedback

Report bugs and suggest ideas in the [Volume for Roon thread](https://community.roonlabs.com/t/volume-for-roon-control-roon-from-your-mac-menu-bar/328399) on the Roon forum, or use the address in **Settings → Feedback**. **Copy Diagnostics** in Settings gives details that help with a bug report.

## Privacy

Volume for Roon has no analytics. It talks to your Roon Server on your local network, and once a day it checks GitHub for a new version. The check sends no personal data; GitHub sees your IP address and the app's version, as with any download. Turn it off in **Settings → Updates**. Searches are run by Roon; with **Include streaming services** on, Roon also sends them to your streaming services. When you choose **Copy Song Link**, and only then, the app sends the song's title and artist to Apple's public music search to find the link. The link opens a page on musiclink.one, which is not run by this app. The address holds only Apple's number for the song.

The app keeps settings, pairing data and recent track information in `~/Library/Application Support/RoonVolume`, and a log in `~/Library/Logs/roon-volume.log`. Copy Diagnostics may include device and zone names; check it before you share it.

The app runs a small service on `127.0.0.1:7878` that only this Mac can reach. Every request to it needs a private token, so web pages and other people's accounts can't use it. See [SECURITY.md](SECURITY.md).

## Uninstall

Turn off **Open at login** in Settings, quit the app, and move it to the Trash. To remove everything, also delete `~/Library/Application Support/RoonVolume` and `~/Library/Logs/roon-volume.log`, and remove the extension in Roon under **Settings → Extensions**.

## Build from source

See [PROJECT_NOTES.md](PROJECT_NOTES.md) for building, testing and packaging. If you installed an earlier version with `install.sh`, follow its [migration steps](PROJECT_NOTES.md#move-from-a-source-installation) before installing the app.

## Licence

MIT. See [LICENSE](LICENSE). The app includes Node.js and Roon's extension libraries; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Roon is a trademark of Roon Labs LLC.
