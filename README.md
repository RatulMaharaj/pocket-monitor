# Pocket Monitor

A Mac app for monitoring a DJI Osmo Pocket 3 on a bigger screen while the camera keeps recording to its own card.

The Pocket 3's screen is two inches across. If you're filming yourself, you're not going to be able to judge framing, focus or exposure from a metre away. DJI's Mimo app solves this on a phone. Pocket Monitor does the same job on a Mac: plug the camera in over USB, put it in Webcam mode, and you get the live picture in a window you can put full screen, with the tools you'd normally want next to it.

It lives in the menu bar. The monitor is a window you open from there.

## What you get

- **The live picture**, windowed or full screen, with an optional mirror for filming yourself.
- **LUT preview.** Load a `.cube` file, or pick from DaVinci Resolve's LUT folder, which the app lists for you. Two LUTs can be chained, so you can put a D-Log M to Rec.709 conversion first and your look second. The LUT only changes what you see. The camera's recording is untouched.
- **Framing guides**: 9:16, 4:5, 1:1 and 2.39:1 crops, a thirds grid, a centre mark, and stand-in overlays showing where TikTok and Instagram Reels put their buttons and captions. You can load your own overlay image too.
- **Gimbal control**: pan, tilt, zoom, roll and recentre, from an on-screen pad, the arrow keys, or by dragging the picture.
- **Scopes**: an RGB histogram with clipping marks, and stereo level meters for the camera's microphone.
- **Recording to the Mac**, as a second copy of the feed with the camera's sound, saved to `~/Movies/Pocket Monitor`.
- **Screenshots**, with a 3, 5 or 10 second timer.
- **A teleprompter** over the picture. It scrolls at a speed you set with a slider, or follows your voice.
- **A virtual camera**, so Zoom, Meet or OBS can use the picture with the LUT already applied. macOS wants you to approve it once; see [Permissions](#permissions).

The side panels and the bottom bar are translucent and sit over the picture. Each side panel collapses (keys `1` and `2`), and `Tab` hides everything.

## What it can't do

The Pocket 3 only exposes pan, tilt, zoom and roll over USB. Exposure, ISO, shutter and white balance have no USB control, so you still set those on the camera.

The app can't start or stop the recording on the camera's card. That needs the camera's Bluetooth and Wi-Fi link, which isn't available in Webcam mode as far as we could find.

Gimbal control is written for the Pocket 3 specifically. Any other webcam will show a picture, and the gimbal controls stay hidden.

## Installing

Download the latest `PocketMonitor-x.y.z.dmg` or `.zip` from the [releases page](https://github.com/RatulMaharaj/pocket-monitor/releases), open it and drag Pocket Monitor into Applications. It needs macOS 14 or later.

The app has to live in `/Applications`. macOS refuses to install a camera extension from an app that is running from Downloads or from the disk image, so the virtual camera only works from there.

Then connect the Pocket 3 over USB-C, choose Webcam on the camera's screen, and open Pocket Monitor. The camera icon in the menu bar is the app, and the monitor window opens from its menu.

## Permissions

macOS asks for three things, and each one maps to something you can see in the app.

**Camera.** The app asks the first time the monitor window opens. This is how it reads the Pocket 3's picture. If you say no, you get a "Camera permission needed" message and no picture. You can change the answer in System Settings, Privacy & Security, Camera.

**Microphone.** It asks the first time you switch on the audio meters, start a recording, or use the teleprompter's Follow voice. The app listens to the camera's own microphone for the level meters and for the sound in recordings. If you say no, the picture still works, recordings are silent and the meters stay empty. The setting is in System Settings, Privacy & Security, Microphone.

**The virtual camera.** This one takes more steps, because macOS treats a camera that other apps can see as a system extension and wants you to approve it by hand.

1. Switch on "Virtual camera" in the Output group of the right panel, or from the menu bar icon.
2. macOS shows a "System Extension Blocked" notice the first time. The app now says it is waiting for you to allow it.
3. Open System Settings, General, Login Items & Extensions. Scroll down to Extensions and click the ⓘ beside Camera Extensions.
4. Switch on "Pocket Monitor Camera" and confirm with Touch ID or your password.

After that, a camera called "Pocket Monitor" shows up in Zoom, Meet, OBS, QuickTime and any browser. You only approve it once.

A few things about the virtual camera are worth knowing:

- It carries the picture the way you see it in the monitor, so a LUT you have switched on is applied, and Mirror flips it too. Turn Mirror off before a call unless you want the other side to see you reversed.
- The picture comes from the monitor's page, which keeps running when you close or hide the window while the virtual camera is on. Quitting the app stops it, and other apps then see a card saying "Open Pocket Monitor to start the picture".
- It is 1080p at 30 fps. A 4K feed from the camera is scaled down for it.
- To take it off your Mac again, choose "Remove Virtual Camera…" from the menu bar icon, or switch it off in the same Camera Extensions list.

Nothing leaves your Mac. The app talks to a small server of its own on `127.0.0.1`, which only answers the monitor window. Recordings go to `~/Movies/Pocket Monitor` and screenshots to `~/Downloads`. macOS may ask once whether the app is allowed to use your Downloads folder.

Gimbal control needs no permission. It uses plain USB control requests, which macOS allows any app to send.

## Building

You need macOS 14 or later, Xcode, [pnpm](https://pnpm.io) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
make run        # build the app and open it
make install    # build it and copy it to /Applications
```

The virtual camera is a macOS camera extension, and macOS will only load one from an app signed by an Apple developer team. If you're signed in to Xcode (Settings, Accounts) and have an Apple Development certificate, `make app` signs the build with your team and includes the virtual camera. The first build registers your Mac as a development device on that team, because a development signing profile lists the Macs it is valid on. Without a team the build still works, and the virtual camera switch is left out.

## Releasing

Pushing a tag builds and publishes a release:

```sh
git tag v0.2.0 && git push origin v0.2.0
```

The workflow in `.github/workflows/release.yml` builds the app on a GitHub runner, signs it with a Developer ID certificate, sends it to Apple to be notarised, and attaches a `.dmg` and a `.zip` to a new GitHub release. The tag is the version number.

It needs six repository secrets:

| Secret | What it is |
| --- | --- |
| `MACOS_CERTIFICATE_P12_BASE64` | A "Developer ID Application" certificate with its private key, exported from Keychain Access as a `.p12` and base64 encoded |
| `MACOS_CERTIFICATE_PASSWORD` | The password you gave that `.p12` |
| `MACOS_PROVISIONING_PROFILE_BASE64` | A Developer ID provisioning profile for `com.ratulmaharaj.pocketmonitor` with the System Extension capability, base64 encoded |
| `APPLE_API_KEY_ID` | The ID of an App Store Connect API key, used for notarising |
| `APPLE_API_ISSUER_ID` | The issuer ID shown beside your App Store Connect API keys |
| `APPLE_API_PRIVATE_KEY_BASE64` | That key's `.p8` file, base64 encoded |

The provisioning profile is the unusual one. Installing a system extension is a restricted entitlement, and macOS only honours it when the app carries a profile from Apple that grants it. You create the profile once at developer.apple.com under Profiles, choosing Developer ID as the type, and it lasts for years.

If you fork this, the bundle identifier `com.ratulmaharaj.pocketmonitor` belongs to another team, so you'll need to change it in `project.yml`, `scripts/build-app.sh` and the files in `Resources` before your own profile will match.

## Running it in a browser

The interface is a web page, and you can run it without the Mac app:

```sh
pnpm install
pnpm dev
```

This opens it in your browser with the Vite dev server standing in for the app. Chrome works best. You get everything except the virtual camera.

A hosted copy of the page works too, with less. A web page isn't allowed to send USB commands to a webcam or read your LUT folder, so the gimbal controls and the Resolve LUT list are missing there, and recordings are saved through the browser.

## How it's put together

Most of the app is the web page in `src/`. It reads the camera with `getUserMedia`, draws it through a WebGL shader for the LUTs, and does the guides, scopes, recording and prompter in the browser.

The page needs help with three things, and it asks for them over HTTP on `localhost`: moving the gimbal, listing the LUT folder and writing files to disk. In the Mac app, a small server inside the app answers those calls (`Sources/PocketMonitor`). Under `pnpm dev`, a Vite plugin answers the same calls (`vite.config.js`). This means that the page is the same in both places.

The gimbal is moved by `native/gimbal.c`. The Pocket 3 in Webcam mode accepts the standard UVC camera controls for pan, tilt, zoom and roll. macOS owns the camera's video interface, so the helper sends those control requests on the USB control pipe through IOKit, which works while video is streaming.

The virtual camera is in `Sources/CameraExtension`. The page hands finished frames to the app, and the app passes them to the extension, which other apps see as a camera called "Pocket Monitor".

## Credits

The interface follows the [Looped design system](https://brand.looped.sh). Icons are [Phosphor](https://phosphoricons.com) (MIT). The typefaces are Work Sans and Space Mono, both under the SIL Open Font License; their licence files are in `public/fonts`.

Pocket Monitor is an independent project. It isn't affiliated with or endorsed by DJI.

## Licence

MIT. See [LICENSE](LICENSE).
