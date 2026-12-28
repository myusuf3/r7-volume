<p align="center"><img src="icon/AppIcon.png" width="160" alt="R7 Volume icon"></p>

# R7 Volume

Use your Mac's volume keys, or any dial that sends them, to change the volume of
a FiiO R7.

When an R7 is connected over USB it gives macOS no volume control, so the volume
keys do nothing and you have to reach for the knob. R7 Volume sends those key
presses to the R7 over your local network and changes its own volume. The audio
going over USB is not touched.

It is two small pieces: a menu bar app for the Mac, and a helper that runs in the
background on the R7.

## What you need

- A FiiO R7. It was built against firmware 1.0.5; other versions and other FiiO
  players are untested.
- A Mac with macOS 13 or later, Apple Silicon or Intel.
- Both on the same local network.

## Install

Get both files from the [latest release](https://github.com/myusuf3/r7-volume/releases).

### On the R7

1. Switch to Android mode. In Chrome, download `R7-Volume-Helper-….apk` from the
   release page and open it.
2. Android asks whether Chrome may install apps. Turn on **Allow from this
   source**, go back, and tap **Install**. You can turn it off again afterwards.
3. Open **R7 Volume** on the R7. It shows a 16-character pairing code.

### On the Mac

1. Unzip `R7-Volume-….zip` and move **R7 Volume** to Applications before opening it.
2. Open it. The app is not notarized by Apple, so macOS blocks it the first time.
   Go to **System Settings → Privacy & Security**, scroll down, and click **Open
   Anyway**. On macOS 13 and 14 you can instead Control-click the app and choose
   **Open**.
3. Turn on **R7 Volume** in Accessibility settings when asked. macOS requires this
   for any app that handles the volume keys. If it isn't listed, click **+** and
   choose it from Applications.
4. Type the pairing code, then allow access to the local network if asked.
5. Switch the R7 back to USB DAC mode and choose **FiiO R7** as the Mac's sound
   output.

Turn on **Open at Login** in the menu to keep it running.

## Good to know

- The keys only control the R7 while it is the Mac's selected sound output. With
  any other output they work as usual.
- After updating the Mac app, macOS may ask for the Accessibility permission again.
  If it already looks on, turn it off and on.
- FiiO's modes close apps you have open. The helper stays out of the recent apps
  list so it should keep running, but if the Mac can't find the R7, open
  **R7 Volume** on it again.
- Pure Music mode blocks other apps and may stop the helper.

## Security

The Mac and the R7 prove to each other that they know the pairing code with every
message, and a recorded message can't be used again. Traffic is not encrypted:
someone on your network could see the volume level, but not change it. The only
things the helper accepts over the network are reading and changing the volume. It
starts when the R7 does, and keeps the processor and Wi-Fi awake so it can answer. To make a new code, clear the app's storage in the R7's settings.

To check a download, compare it with `SHA256SUMS` from the release:

```sh
shasum -a 256 -c SHA256SUMS
```

## Build

You need Xcode, a JDK (17 or later), and `aapt2` and `apksigner` from the Android
build tools on your `PATH`. If those two are missing, the script gets them with Nix.

```sh
./build.sh test      # run the tests
./build.sh           # test, then build both pieces into dist/
./build.sh install   # also put the Mac app in /Applications
```

The first build makes a signing key for the helper in
`~/Library/Application Support/R7Volume Signing/helper.keystore`. Keep it: Android only
accepts updates signed with the same key.

## Uninstall

Quit R7 Volume, delete it from Applications, and delete
`~/Library/Application Support/R7Volume`, which holds the pairing code. Uninstall **R7 Volume** on the R7.

---

Not affiliated with or endorsed by FiiO. MIT licensed; see `LICENSE`.
