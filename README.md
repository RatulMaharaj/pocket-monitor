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
- **A teleprompter** over the picture. It scrolls at a fixed speed, or follows your voice.
- **A virtual camera**, so Zoom, Meet or OBS can use the picture with the LUT already applied. This one has a condition; see [Building](#building).

The side panels and the bottom bar are translucent and sit over the picture. Each side panel collapses (keys `1` and `2`), and `Tab` hides everything.

## What it can't do

The Pocket 3 only exposes pan, tilt, zoom and roll over USB. Exposure, ISO, shutter and white balance have no USB control, so you still set those on the camera.

The app can't start or stop the recording on the camera's card. That needs the camera's Bluetooth and Wi-Fi link, which isn't available in Webcam mode as far as we could find.

Gimbal control is written for the Pocket 3 specifically. Any other webcam will show a picture, and the gimbal controls stay hidden.

## Building

You need macOS 14 or later, Xcode, [pnpm](https://pnpm.io) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
make run        # build the app and open it
make install    # build it and copy it to /Applications
```

The first time it opens, macOS asks for the camera and the microphone.

The virtual camera is a macOS camera extension, and macOS will only load one from an app signed by an Apple developer team. If you're signed in to Xcode (Settings, Accounts) and have an Apple Development certificate, `make app` signs the build with your team and includes the virtual camera. The app then has to be in `/Applications` before macOS will let you switch it on. Without a team the build still works, and the virtual camera switch is left out.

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
