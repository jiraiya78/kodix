# Kodix

A fast, artwork-led player for the films, series and photos on your own network folders.
One app for Windows and for Android phones, tablets and TV boxes.

**Website: [kodixmediacenter.pages.dev](https://kodixmediacenter.pages.dev/)**

- Browses from a library kept on the device, so nothing waits for the server
- Opens SMB shares with a user name and password, kept in Windows Credential Manager or the Android Keystore
- Opens web folders over WebDAV (`https://…`) with a user name and password, for watching away from home from your own server; read only
- Turns any folder off and on again, for when the same films are reachable two ways
- Takes a picture from the video itself when a title has no artwork
- Plays short scenes from a film behind its page, and opens its trailer in YouTube (the trailer needs a TMDB key)
- Saves downloads to internal storage, an SD card or a USB drive on Android
- Plays nearly everything, including RealVideo, using [mpv](https://mpv.io)
- Brings all films to the same loudness
- Downloads films and episodes to watch away from home, after showing the space they need
- Artwork and descriptions from TMDB, shared between devices through a `.kodix` folder next to the films
- Updates itself from this page

## Install

Take the newest files from [Releases](../../releases/latest):

| Device | File |
| --- | --- |
| Android phone or newer tablet | `Kodix-<version>-arm64.apk` |
| Any Android device, TV boxes too | `Kodix-<version>.apk` |
| Windows | `Kodix-<version>-windows.zip`: unpack it anywhere, start `kodix.exe` |

Later versions can be installed in Kodix itself: Settings, Check for updates.

For artwork, get a free key at [themoviedb.org](https://www.themoviedb.org) (Settings, API) and enter it in Kodix under Settings.

## Build

Needs Flutter, plus Visual Studio with C++ for Windows and the Android SDK for Android.

```
flutter test
flutter build windows --release
flutter build apk --release --target-platform android-arm,android-arm64
```

`tool/release.sh` builds all files of a release. The sound and player tests need a Windows build first.
Android packages are signed with the debug key of the computer that builds them; Android only updates an app with packages from the same key.

## Licence

Kodix is free software under the [GNU General Public License, version 3](LICENSE).

It contains, in `packages/`:

- [media_kit](https://github.com/media-kit/media-kit) (MIT), partly changed; see the `KODIX.md` in each folder
- mpv and FFmpeg for Windows, built by [shinchiro](https://github.com/shinchiro/mpv-winbuild-cmake/releases/tag/20261210) (GPL)
- mpv and FFmpeg for Android, built by [media-kit](https://github.com/media-kit/libmpv-android-video-build/releases/tag/v1.1.11) (GPL)

The pages linked above hold the build scripts and sources of these engines.
Shares are opened on Android with [smbj](https://github.com/hierynomus/smbj) (Apache 2.0). Subtitles on Android use Roboto.

This product uses the TMDB API but is not endorsed or certified by TMDB.
