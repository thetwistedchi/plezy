# Plezy Retrowave on Samsung TVs (experimental)

A build of Plezy Retrowave for Samsung TVs with Tizen 6.0 (2021) or newer, kept on the `tizen` branch. The TV part
(player, build scripts) comes from [Cinara](https://github.com/rusty4444/cinara), another GPL-3.0 fork of Plezy 2.x.

## What is different on the TV

| Area | On Samsung TVs |
| --- | --- |
| Playback | The TV's own player instead of mpv, with video on a hardware layer behind the app |
| DTS, TrueHD, FLAC and ALAC sound in videos | The TV can't decode them: another track in the same language is used, otherwise the server converts only the audio |
| AAC sound that cuts out | Some AAC tracks go silent at a fixed spot on Samsung TVs. **Fix audio** in the player's settings has the server convert the sound of that series or movie to Dolby Digital and copies the picture. Settings > Video Playback has a switch for all AAC sound |
| Files the TV refuses | If the TV's player rejects a file before the first frame, the app reopens it once as a server stream (MPEG-TS), so it plays with a slightly longer start |
| Screensaver | While audio plays and no button is pressed: moving cover, moving app logo, clock or black screen, after 1 to 15 minutes (Settings > Audio player). Any button ends it without doing anything else |
| Subtitles | Embedded text subtitles work, as plain captions with the app's size, color and position. Image subtitles (PGS, VobSub), ASS styling and separate subtitle files don't; have the server burn them in |
| Left out | Browser, YouTube, Free on plex.tv, downloads, update check |
| Hidden settings | Everything that needs mpv: audio and subtitle delay, night mode, equalizer, normalization, channel limit, HDR brightness, fit height, shaders, mpv.conf |

All of it hangs on `kTizenBuild` (`lib/utils/tizen_build.dart`), which is only true in the TV build. Tizen reports itself
as Linux, so code for desktop Linux asks `isLinuxDesktop(Platform.isLinux)`.

## Building

A push to the `tizen` branch starts the workflow "Samsung TV (Plezy Retrowave)". The finished `.tpk` is an artifact of
that run (2021 TVs). Other model years: run `scripts/tizen/build.sh 6.5` (2022 to 2025) or `10.0` (2026), or start the
workflow by hand once it is on the default branch.

On your own computer (Linux or WSL), with flutter-tizen, the Tizen SDK and the .NET SDK installed:

```bash
scripts/tizen/build.sh 6.0 <certificate-profile>
```

A Tizen version number has three parts, so 1.5.1.1 shows up as 1.5.101 on the TV.

## Installing

1. On the TV: Apps, enter `12345`, switch Developer Mode on, enter the computer's IP address, restart the TV.
2. Open [Apps2Samsung](https://github.com/Apps2Samsung/Apps2Samsung) on a computer in the same network, choose the `.tpk`
   as your own app and install it. The package has to be signed with a Samsung certificate for that TV.

Install updates with the same certificate: the TV refuses a package signed by someone else until the old app is removed,
and removing it also removes its sign-in and settings.

## Logs from the TV

Build with `REMOTE_LOG_URL=http://<computer>:<port>/log scripts/tizen/build.sh 6.0 <profile>` and the app sends its log
to that address. Off in normal builds.
