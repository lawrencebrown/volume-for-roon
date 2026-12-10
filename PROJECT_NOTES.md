# Build and installation guide

## Move from a source installation

Quit Volume for Roon in Settings. In the original checkout, run `bash uninstall.sh` without options. This removes the old app and login service and keeps the pairing data. Then install the app from the disk image.

The app detects the old LaunchAgent by its plist. If that file remains, the app expects launchd to manage the service. A stale plist can prevent startup.

## Check the source

Use a Mac with Xcode, Git, Node.js 24 and npm. Run these commands in the repository root.

```sh
npm --prefix daemon ci --ignore-scripts
bash check.sh
xcodebuild -project RoonVolume.xcodeproj -scheme RoonVolume -destination platform=macOS CODE_SIGNING_ALLOWED=NO test
```

The Xcode project comes from `project.yml`. Use XcodeGen to regenerate it after changes to the project structure. The Xcode app expects the development LaunchAgent. Run tests on a separate account if a production installation is in use.

## Install from source

Run `bash install.sh` only if you want the development installation. It replaces the app in Applications and installs a per-user LaunchAgent. The agent runs at login and continues when the menu app quits. Keep Node installed at the same path. Run the installer again if that path changes.

Use `bash doctor.sh` for diagnostics, `bash restart.sh` to restart the agent and `bash logs.sh` to read logs. These scripts apply to the development installation.

## Build the disk image

The release script builds both Mac architectures. It checks the pinned Node archives against SHA-256 values, includes dependency licences and signs the helper before the app. The packaged service runs Node with JIT disabled. The app holds a pipe open for the life of the service.

For a local build, run `SIGN_IDENTITY=- bash release.sh`. For distribution, use a Developer ID Application certificate and an Apple notary profile in Keychain.

```sh
export SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)'
xcrun notarytool store-credentials roon-volume
NOTARY_PROFILE=roon-volume bash release.sh
```

Create the profile once. Omit NOTARY_PROFILE for a review image without notarization. With a profile, the script submits the app and disk image separately, attaches both tickets and checks Gatekeeper. It writes the final image to `dist/` and removes its staging directory however the build ends.

For a version change, update the app plist, Xcode project settings, project.yml and both npm manifests. The service reads its version from package.json.

## Updates

The app uses [Sparkle](https://sparkle-project.org) to offer new versions. `packaging/sparkle.sh` downloads the pinned release and checks its SHA-256; the release script embeds the framework without its XPC services, which are only for sandboxed apps, and signs it before the app.

Updates are signed with an EdDSA key kept in the login Keychain under the account `volume-for-roon`. Its public half is `SUPublicEDKey` in `app/Info.plist`. Keep a backup of the private key (`generate_keys --account volume-for-roon -x <file>` from Sparkle's `bin` folder, then store the file somewhere safe and delete it): without it, installed copies can't accept another update.

The app reads its feed from `releases/latest/download/appcast.xml`, so each GitHub release carries its own feed. After notarizing:

```sh
bash packaging/make-appcast.sh dist/VolumeForRoon-1.7.0.dmg release-notes.md
```

Upload `dist/appcast.xml` to the release with the disk image. The script signs the image and the feed; the app refuses a feed or image that doesn't match the key. A scheduled check never opens a window: a dot appears on the menu bar icon and the menu offers **View Update…**.

## Runtime files

- `app/RoonVolume.swift` contains the menu, Settings, local service client and process management.
- `app/RoonModels.swift` contains the status and transfer models.
- `app/SetupGuide.swift` contains the first-run setup window and the menu's setup, problem and update notices.
- `app/Updates.swift` starts Sparkle and holds a found update for the menu instead of opening a window.
- `app/JourneySimulator.swift` simulates Roon for the setup journey. Open the app with `--simulate` to try it, or `--simulate-export <folder>` to save a picture of each step. It never contacts the real service.
- `daemon/daemon.js` connects to Roon and serves the local API. Keep its original extension ID (`com.lawrencebrown.kef-volume`, from the project's earlier name) for existing pairings.
- `packaging/check-helper.cjs` tests the packaged runtime with temporary data, a temporary port and simulated discovery.
- `packaging/icon.swift` renders the Finder icon from the menu mark.
