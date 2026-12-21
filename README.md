<h1>
  <img src="assets/plezy.png" alt="Plezy Retrowave logo" height="24" style="vertical-align: middle;" />
  Plezy Retrowave
</h1>

> [!WARNING]
> **Disclaimer:** This fork is 100% vibecoded (written entirely with AI assistance) and is intended only for my personal use and preferences. It comes with no support, no guarantees and no promise of stability. Use it at your own risk; for a maintained client, use the original [Plezy](https://github.com/edde746/plezy).

An unofficial fork of [Plezy](https://github.com/edde746/plezy) for Windows and Android / Android TV. It keeps everything Plezy does and adds a retrowave look, ratings from the major movie sites, Plex's free movies and shows, a YouTube tab and a built-in browser.

Current version: **1.5.2.1**. What changed in each version is in the [release notes](https://github.com/thetwistedchi/plezy/releases).

## Download

From the [Releases page](https://github.com/thetwistedchi/plezy/releases):

| File | What it is |
| --- | --- |
| `plezy-retrowave-installer.exe` | Windows installer (x64), installs as **Plezy Retrowave** next to a regular Plezy |
| `plezy-retrowave-x64-portable.7z` | Windows portable build: unzip and run `plezy.exe` |
| `plezy-retrowave-arm64.apk` | Android and Android TV, 64-bit (e.g. NVIDIA Shield, current phones) |
| `plezy-retrowave-universal.apk` | Android for any device, including 32-bit TV sticks (larger) |
| `plezy-retrowave-macos.dmg` | macOS, experimental |

The builds are not code-signed:
- **Windows:** SmartScreen warns on first launch: **More info**, then **Run anyway**.
- **macOS:** move the app to Applications and open it once, then **System Settings > Privacy & Security > Open Anyway**.
- **Android:** install by sideloading, e.g. `adb install plezy-retrowave-arm64.apk`.

Plezy Retrowave installs as its own app, next to an existing Plezy.

## What is different from Plezy

**Look**
- A **Retrowave** theme (night purple, violet, magenta and cyan) as the default. Plezy's other themes are still available.
- AI-generated **neon-sign icons** throughout the app (cyan tubes with magenta accents and a soft glow), neon poster badges, glowing section titles and a neon details page. On TVs the glow is left out to keep scrolling smooth.

**Details and ratings**
- A **Ratings & links** row on every movie and show (Letterboxd, Trakt, IMDb, Rotten Tomatoes, TMDB, Metacritic, MyAnimeList) and a **rating median** on posters, with a side-by-side breakdown of every score. Optional MDBList and OMDb keys add more sources.
- **Similar in your library**: titles from the same library that share genres.
- **Film series**: every part of a movie's series, with the ones missing from your library marked.
- **Languages per library**, for example Japanese audio with German subtitles for anime.
- Quality, HDR and audio language pills on posters, studio, producer and director on the details page, a larger **Play** button, and on desktop a poster preview on hover.
- **Audio and subtitle pickers** below Play, with a description of each track.
- **German voice actors** from the Deutsche Synchronkartei under the cast while German audio is selected (can be turned off).

**Libraries and Home**
- Quick filters (unwatched, 4K, HDR, audio language), saved filter sets, **Surprise me**, a search box per library (also by original titles and titles in other languages), an A to Z bar and a startup library.
- **Hide watched** per Home row, longer rows (40 titles) and **Show all** on Recently added rows.
- **Row design** per Home row: standard, posters, wide backdrops or small posters.
- **Rows per library type**: kinds of rows you don't want (like "More by …" or "Most played in …") can be switched off for music, podcasts, audiobooks, movies and so on, on Home and in the libraries.
- **Keep top bar visible** while scrolling, app-wide or per library (also for the YouTube feed).
- With several servers, Home and the library list show up as soon as the quick servers answer; slow servers are added when they respond.
- **Upcoming episodes**, **Upcoming movies**, **Upcoming on disc**, **Kids** and **Free on plex.tv** are entries in the libraries list that can be moved or hidden; the Upcoming entries and Kids can also be Home rows, and TV libraries get an Upcoming tab.

**Player**
- **Play from start** next to Resume, trailers in the player, audio, subtitles and zoom remembered per title, a 4K / HDR badge and a neon **Skip intro / credits** button, and per-series settings for skipping and audio and subtitle language.
- **Fit height**: black bars baked into a video are found and cut off, so wide films fill ultrawide screens.
- A **mini player** bar (Plex and YouTube, Windows) to keep watching while browsing; Back can minimize instead of closing.
- **HDR and SDR brightness boost** and a brighter HDR tone curve (Windows), click to pause, and badges for the playing quality and audio format.
- Neon icons for all player controls, in the app's player and the YouTube player alike, or calmer pastel ones as a setting.
- **Track languages**: tracks without a language tag show the language from their name, file name or subtitle text instead of "Unknown".
- **Night mode** audio, skipping of Jellyfin recap, preview and ad segments, and subtitle search on Jellyfin and Emby.

**Free on plex.tv**
- Plex's free, ad-supported movies and shows as their own section, with search, the Plex watchlist, continue watching and a season and episode list. Titles play full screen in Plex Web inside the app (Windows and Android), signed in with your Plex account.

**Browser** (Windows; Android as a beta)
- Tabs, bookmarks, private tabs, a pop-up blocker, HTTPS upgrades, tracking prevention, Dark Reader and an ad blocker (Brave's adblock-rust with uBlock Origin's lists).
- Reader view, playing a page's video in the app's player, and importing bookmarks from other browsers.
- Bookmarks bar, sites pinned to the new tab page and Chrome extensions on Windows (Proton Pass in one click).
- Downloading a page's video for licence-free, DRM-free content: plain video files and HLS streams (joined into one file, with a choice of quality). Copy-protected videos, live streams and YouTube are not downloaded.

**Music, audiobooks, audio dramas and podcasts**
- Music libraries can be marked as audiobooks, audio dramas or podcasts: skip buttons, speed per book, continue where you stopped, chapters, bookmarks, a sleep timer (end of chapter, track or folder) and "Only this track".
- Recommended rows for books and podcasts (Continue listening, Next in your series, New episodes and more) and sorting of tracks and albums, also in reverse.
- Podcasts: ad chapters are skipped, a fixed intro and outro can be cut per podcast, and each episode shows its release date.
- Volume levelling (ReplayGain or automatic), fading between albums, an equalizer, night mode, lyrics from LRCLIB when the server has none, scrobbling to ListenBrainz and Last.fm, music statistics, and Plex radio stations and "Sonically similar".

**YouTube** (Windows; Android and Android TV as a beta)
- A tab with the newest videos of the channels you follow, channel groups, **Continue where you left off**, search, minimum length and word filters, NEW markers, a notification history and a watchlist of your own. No account is needed: channels are added by link or @handle, and channel pages, playlists and video lengths work without one.
- Played in the app with the retrowave controls: SponsorBlock, DeArrow, chapters, captions, audio tracks, audio only, speed and captions per channel, Play all in different orders, Play next / Play later, the next video of a channel playlist in "More from", and Return YouTube Dislike counts.
- **Sign in with a code** (as on a TV, no Google Cloud project): your subscriptions in the feed, Watch later, History, your playlists, a **Recommended** row, likes and subscribing, watched videos added to your YouTube history and progress from other devices taken over.
- Optional Google sign-in for comments (read, write, moderate on your own videos). On Windows, YouTube Premium plays without ads through the player's own sign-in, which also imports bell channels and likes comments.

**Android and Android TV**
- Free on plex.tv is controlled with the remote.
- The browser works with the remote: it selects links and buttons, offers an optional pointer, and a phone can be used as remote through a QR code.
- Holding Back goes to the home screen, and **Remote shortcuts** under Settings lists what each button does.
- YouTube tab as a beta, laid out for the remote: one row of view, group, sort and filter chips, each video one stop (hold OK for its menu), and player controls that open with Up or Down.

**Your viewing**
- **Kids library**: the kids, family and animation movies and shows of all servers up to an age limit you choose, with filters, as an entry in the libraries list and a Home row, with a "New in Kids" row for titles added lately.
- **Upcoming episodes**: next air dates of every show in your TV libraries (from TVmaze), plus the shows you follow on Trakt when signed in to Trakt. Aired episodes stay listed for a chosen number of days, and reminders announce new episodes of chosen shows when they air.
- **Upcoming movies** and **Upcoming on disc**: entries in the libraries list (like Upcoming episodes) with the movies coming to cinemas, streaming and Blu-ray/DVD over the next three months, by day (from Trakt, no sign-in needed). Home rows with Today/Tomorrow marks, release-day reminders and hiding single movies.
- **Watch statistics** (sidebar, above Settings): hours, films, episodes, streaks, most watched shows, rewatches, directors and actors with pictures, genres, decades and a year in review. Every number opens the titles behind it.
- **Trakt history import** (Settings).

**General**
- Press **?** for all keyboard shortcuts.
- Game controller input can be turned off under **Settings > Controls** (desktop).
- A lighter visual-effects tier for weak TV sticks, chosen automatically or by hand.
- The log is kept in a file; after an unexpected close the app offers the previous session's log.

**Updates**
- The app checks this fork's releases and updates itself (Windows installer and Android in place, the portable build opens the download page). After an update it shows what is new.

## Known limitations

- Windows is the main platform. Android gets less testing, and the macOS build is experimental (no YouTube tab, no browser).
- The YouTube tab on Android is a beta; YouTube Premium (ad-free playback) and the mini player are available on Windows only.
- The browser on Android is a beta: file downloads can't be paused (video downloads can), websites get no camera, microphone or location access, and private tabs need a recent Android System WebView.
- Free on plex.tv plays in Plex Web with Plex's ads, not in the app's own player.
- Upcoming movies and Upcoming on disc use Trakt's dates, which are mostly the US release.
- Letterboxd scores, the YouTube player, the sign-in with a code and the YouTube channel pages rely on unofficial interfaces and can stop working when those sites change.
- The builds are not code-signed, so Windows and macOS warn on first launch (see Download).

## Building

Building needs the Rust toolchain (rustup) for the browser's ad blocker; for Android also its targets:

```
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
```

## Credits

SponsorBlock and DeArrow data from [sponsor.ajay.app](https://sponsor.ajay.app) (CC BY-NC-SA 4.0), dislike estimates from [Return YouTube Dislike](https://returnyoutubedislike.com), ad blocking by Brave's [adblock-rust](https://github.com/brave/adblock-rust) with [uBlock Origin](https://github.com/uBlockOrigin/uAssets)'s filter lists.

---

# About Plezy (upstream)

Everything below is the upstream Plezy README. Plezy is a modern client for Plex, Jellyfin, and Emby on desktop, mobile, and TV, built with Flutter by [edde746](https://github.com/edde746). Plezy Retrowave is an unofficial fork and is not affiliated with the Plezy project; please report fork-specific issues here, not upstream.

<p>
  <a href="https://plezy.app">Website</a> ·
  <a href="https://plezy.app/#screenshots">Screenshots</a> ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

<p align="center">
  <img src="assets/readme-showcase.webp" alt="Plezy mobile screenshots" width="900" />
</p>

## Download upstream Plezy

<a href='https://apps.apple.com/app/apple-store/id6754315964?pt=128238902&ct=GitHub&mt=8'><img height='60' alt='Download on the App Store' src='./assets/app-store-badge.png'/></a>
<a href='https://play.google.com/store/apps/details?id=com.edde746.plezy&referrer=utm_source%3Dgithub%26utm_campaign%3Dreadme_badge'><img height='60' alt='Get it on Google Play' src='./assets/play-store-badge.png'/></a>
<a href='https://www.amazon.com/gp/product/B0GK65CVS1'><img height='60' alt='Available at the Amazon App Store' src='./assets/amazon-badge.png'/></a>
<a href='https://get.microsoft.com/installer/download/9n5r1s1t68h7?referrer=appbadge&cid=github'><img height='60' alt='Get it from Microsoft' src='./assets/microsoft-badge.png'/></a>

| Platform | Download |
| --- | --- |
| macOS | [DMG (x64, arm64)](https://github.com/edde746/plezy/releases/latest/download/plezy-macos.dmg) |
| Linux x64 | [.deb](https://github.com/edde746/plezy/releases/latest/download/plezy-linux-x64.deb) · [.rpm](https://github.com/edde746/plezy/releases/latest/download/plezy-linux-x64.rpm) · [.pkg.tar.zst](https://github.com/edde746/plezy/releases/latest/download/plezy-linux-x64.pkg.tar.zst) · [.flatpak](https://github.com/edde746/plezy/releases/latest/download/plezy-linux-x64.flatpak) · [.AppImage](https://github.com/edde746/plezy/releases/latest/download/plezy-linux-x64.AppImage) · [portable tar.gz](https://github.com/edde746/plezy/releases/latest/download/plezy-linux-x64.tar.gz) |
| Linux arm64 | [.deb](https://github.com/edde746/plezy/releases/latest/download/plezy-linux-arm64.deb) · [.rpm](https://github.com/edde746/plezy/releases/latest/download/plezy-linux-arm64.rpm) · [.pkg.tar.zst](https://github.com/edde746/plezy/releases/latest/download/plezy-linux-arm64.pkg.tar.zst) · [.flatpak](https://github.com/edde746/plezy/releases/latest/download/plezy-linux-arm64.flatpak) · [.AppImage](https://github.com/edde746/plezy/releases/latest/download/plezy-linux-arm64.AppImage) · [portable tar.gz](https://github.com/edde746/plezy/releases/latest/download/plezy-linux-arm64.tar.gz) |

<details>
<summary>Install with a package manager</summary>

### macOS — Homebrew

```bash
brew install --cask plezy
```

Installed from the old `edde746/plezy` tap? After `brew update` moves Plezy to the official cask, run `brew untap edde746/plezy`.

### Windows — WinGet

```bash
winget install edde746.Plezy
```

### Linux — Flatpak

Install Flatpak with your distribution's package manager, download the bundle for your architecture above, then run:

```bash
flatpak remote-add --user --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo
flatpak install --user flathub org.freedesktop.Platform//25.08
flatpak install --user ./plezy-linux-x64.flatpak
flatpak run com.edde746.plezy
```

On arm64, install `plezy-linux-arm64.flatpak`.

<details>
<summary>Sandbox, playback, and folder access</summary>

- Not on Flathub — the remote supplies the Freedesktop runtime only.
- Video playback needs a Wayland session; a pure X11 session shows the interface but cannot create the video plane.
- No host or home filesystem access; app data lives in `~/.var/app/com.edde746.plezy/`. Add host folders through the desktop file chooser portal, and keep download folders writable.
- Network, display, audio, and device access are enabled. `--device=all` (Flatpak 1.14 compatibility) exposes more than GPUs and controllers; session-bus access stays filtered.

</details>

### Linux — AppImage

Download the AppImage for your architecture above, then run:

```bash
chmod +x plezy-linux-x64.AppImage
./plezy-linux-x64.AppImage
```

[Gear Lever](https://flathub.org/apps/it.mijorus.gearlever) and AppImageUpdate update it from the latest release. Without FUSE, add `--appimage-extract-and-run`.

### Arch Linux — Pacman

[Distribution package](https://archlinux.org/packages/extra/x86_64/plezy/).

```bash
sudo pacman -S plezy
```

### Fedora / Red Hat — DNF

[Installation instructions](https://github.com/aldobarr/plezy-rpm) · Community repository by [@aldobarr](https://github.com/aldobarr).

### Nix

[Community package](https://search.nixos.org/packages?channel=unstable&query=plezy) maintained by [@mio-19](https://github.com/mio-19) and [@MiniHarinn](https://github.com/MiniHarinn).

### aerynOS — Moss

[Distribution package](https://github.com/aerynOS/recipes/tree/main/p/plezy).

```bash
sudo moss pad plezy
```

</details>

## Features

### <img src="assets/readme_icons/browse.svg" height="20" alt="" align="center" /> Browse & Discover
- Libraries, collections, and playlists — video and audio
- Shuffle a whole movie or TV library
- Discover hub — Continue Watching, Next Up, trending, and recommendations
- Continue Watching shows a title held in several libraries or on several servers once, and asks which copy to play
- Cross-server search across every connected Plex, Jellyfin, and Emby server, including actors and directors
- Filtering, sorting, and alphabetical jump navigation
- Folder browsing and folder playback — home-video libraries open in folder view
- Resolution, HDR/Dolby Vision, and audio-format badges on cards and detail pages
- Favorites and unwatched library filters[^mb]
- Extras — trailers, deleted scenes, behind-the-scenes

### <img src="assets/readme_icons/explore.svg" height="20" alt="" align="center" /> Explore & Requests
- Explore tab — watchlist, trending, popular, and recommendation rows from Plex Discover[^plex], Trakt, MyAnimeList, AniList, Simkl, and Seerr[^connect]
- Search any connected catalog source
- Catalog titles matched back to your own libraries by external ID
- Seerr — request movies and shows with per-season, 4K, and advanced destination options, and see request status inline
- Watchlist sync — add and remove titles on Plex, Trakt, MyAnimeList, AniList, and Simkl from anywhere in the app

### <img src="assets/readme_icons/playback.svg" height="20" alt="" align="center" /> Playback
- Wide codec support (HEVC, AV1, VP9, and more)
- HDR and Dolby Vision[^hdr]
- Direct play, or transcode presets from 240p/320 kbps to 1080p/20 Mbps
- Multi-version switching with per-version file details
- Full ASS/SSA subtitles with customizable styling
- Online subtitle search & download[^plex]
- Audio & subtitle choices remembered per title, or follow the server's per-episode selections
- Progress sync and resume
- Auto-play next episode with skip intro / skip credits
- Chapter navigation with thumbnail scrub previews
- Playback speed from 0.25x to 8x, audio sync offset, sleep timer (fixed durations or end of video)
- Video zoom 50-200% with pinch, presets, and hotkeys
- Audio passthrough[^pass], output channel limit (5.1 or stereo, with center-channel boost), and loudness normalization
- File Info sheet — every version, file, and stream the server reports
- Ambient lighting and GLSL shader presets[^mpv]
- Picture-in-Picture[^pip]
- Refresh-rate matching[^rrm]
- External player launch (VLC, MX Player, etc.) with progress sync back[^android]

### <img src="assets/readme_icons/music.svg" height="20" alt="" align="center" /> Music
- Music libraries — artist, album, and track browsing with square artwork
- Album and artist screens with play, shuffle, and Instant Mix
- Gapless playback with a full play queue — reorder, remove, play next, add to queue
- Now Playing with synced lyrics[^lyrics], persistent mini-player, and sleep timer
- Background playback with lock-screen, media-key, and notification controls[^bgaudio]
- Offline playback of downloaded albums and tracks
- Streaming quality presets — Original, 320, 192, or 128 kbps

### <img src="assets/readme_icons/live-tv.svg" height="20" alt="" align="center" /> Live TV & DVR
- Live TV channel browsing, tuning, and favorites
- EPG guide with What's On and per-show schedules
- DVR recording rules, scheduled recordings, and a rememberable recording target library[^plex]
- Multi-server Live TV support where available

### <img src="assets/readme_icons/downloads.svg" height="20" alt="" align="center" /> Downloads & Offline
- Download movies, shows, and music for offline playback[^dl]
- Background queue with pause / resume
- Sync rules for automatic downloads, with per-show "Include Specials"
- Offline browsing with watch state sync-back on reconnect

### <img src="assets/readme_icons/watch-together.svg" height="20" alt="" align="center" /> Watch Together
- Rooms on [Open Watch Party](https://openwatch.party) — share a six-character code; friends join from Plezy or another Open Watch Party app
- Everyone plays their own copy from their own server — Plex, Jellyfin, or Emby — matched by catalogue IDs, with a picker when several copies fit
- Synchronized play / pause / seek, host or shared control, room lock, and host handoff
- Public relays by default, or point Plezy at your own self-hosted relay

### <img src="assets/readme_icons/integrations.svg" height="20" alt="" align="center" /> Integrations
- Discord Rich Presence[^desktop]
- Trakt, MyAnimeList, AniList, and Simkl — ratings, watched sync, and real-time scrobbling[^rt]
- Scores from connected trackers on detail pages — Trakt, Simkl, MyAnimeList, and AniList, plus Rotten Tomatoes, Metacritic, Letterboxd, IMDb, and TMDB through MDBList
- Plezy Remote — control desktop and TV from mobile
- Watch Next row and tvOS Top Shelf[^shelf]
- [`plezy://` links](#plezy-links) to open a profile, play a title, or tune a channel from Home Assistant, launchers, or an NFC tag; any movie, show, or episode menu shows its link[^links]

### <img src="assets/readme_icons/customization.svg" height="20" alt="" align="center" /> Platform & Customization
- Desktop, mobile, and TV — full D-pad, keyboard, and gamepad support
- Multiple servers at once — Plex, Jellyfin, and Emby side by side
- Profiles with per-profile downloads, watch state, and settings; Plex Home switching with PIN
- Jellyfin and Emby local-server discovery and multiple URLs per server; Quick Connect sign-in[^jf]
- TV layout options — corner spotlight backdrop, full-card artwork, and Force TV mode on desktop
- Customizable keyboard shortcuts[^desktop]
- Metadata and artwork editing
- Settings import/export
- Localized in English plus 21 translations

[^jf]: Jellyfin only.
[^mb]: Jellyfin and Emby only.
[^plex]: Plex only.
[^connect]: Requires connecting the service under Settings > Services.
[^hdr]: In-app HDR toggle on Windows, macOS, iOS, tvOS, and Linux — Linux needs a colour-managed Wayland compositor. Dolby Vision on Android, macOS, and Apple TV.
[^pass]: Desktop, Android TV, and Apple TV.
[^mpv]: Requires the mpv player backend — Android defaults to ExoPlayer. Not applied to Dolby Vision on Apple platforms.
[^pip]: Android, iOS, and macOS — not on Android TV or Apple TV.
[^rrm]: Windows, Android, and tvOS.
[^android]: Progress sync on Android.
[^lyrics]: Where your server provides lyrics.
[^bgaudio]: tvOS pauses music when the app is backgrounded.
[^dl]: Not available on tvOS.
[^desktop]: Desktop only.
[^rt]: Real-time scrobbling on Trakt and Simkl; MyAnimeList and AniList update on completion.
[^shelf]: Android TV / Fire TV and tvOS.
[^links]: Android, iOS, macOS, and tvOS.

## plezy:// links

Links start Plezy from outside the app. Any link may add `profile=<profile>`: a profile id, a Plex Home user UUID, or a display name (ignoring case; it must match one profile). Plezy switches to that profile first, and a protected profile still asks for its PIN. A link replaces whatever is playing.

| Link | Does |
|---|---|
| `plezy://open` | Opens Plezy |
| `plezy://play?server=<server>&id=<item>` | Plays one item on one server, any backend |
| `plezy://play?type=movie\|show&tmdb=<n>` | Plays a title from whichever server has it. Use `tmdb`, `tvdb`, `imdb=tt<n>`, or `plex=<hash>` (the Plex GUID without `plex://movie/`) |
| `plezy://live?channel=<channel>` | Tunes a Live TV channel by key, number, or call sign. Optional `server=<server>` and `start=beginning\|live` |

For a show, `mode=next` (the default) plays the next episode to watch, and `mode=shuffle` plays the show shuffled. The menu of any movie, show, or episode has **Show link**, and each profile's menu in **Switch Profile** has **Show profile link**. Both show the link as text and a QR code.

```sh
# Android / Android TV, over adb (Home Assistant: remote.turn_on with activity: plezy://...)
adb shell am start -a android.intent.action.VIEW -d "plezy://play?type=show\&tvdb=81189\&profile=Kids"
# macOS
open "plezy://play?type=movie&tmdb=603"
```

On iOS, use the Open URLs action in Shortcuts.

## Building from Source

### Prerequisites
- Flutter SDK 3.47.0+
- A Plex account, or a Jellyfin or Emby server with user credentials

### Setup

```bash
git clone https://github.com/edde746/plezy.git
cd plezy
flutter pub get
scripts/codegen.sh
flutter run
```

<details>
<summary>Code generation</summary>

After modifying model classes or other generated sources:

```bash
scripts/codegen.sh
```

After modifying translations:

```bash
dart run slang
```

</details>

<details>
<summary>Packaging a Flatpak bundle</summary>

Packages an **already fully resolved Linux release bundle** — pinned libmpv and bundled libraries included, not a Flathub source-build manifest. Run it on Linux, on the same architecture as the bundle, after following the bundle preparation steps in [the Linux release workflow](.github/workflows/build.yml): `flutter build linux` alone does not produce all the required bundled libraries.

Install the packaging tools (Debian/Ubuntu shown) plus the native-architecture SDK and runtime:

```bash
sudo apt-get update
sudo apt-get install -y flatpak flatpak-builder imagemagick
flatpak remote-add --user --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo
flatpak install --user flathub org.freedesktop.Platform//25.08 org.freedesktop.Sdk//25.08

BUNDLE_DIR=build/linux/x64/release/bundle
python3 linux/packaging/build-flatpak.py --bundle "$BUNDLE_DIR" --arch x64 --output "$PWD"
```

That writes `plezy-linux-x64.flatpak`, installable with the Flatpak commands above; on arm64, use the prepared arm64 bundle directory and `--arch arm64`. Package from the checkout matching the bundle, since the version comes from `pubspec.yaml`.

Cross-architecture packaging needs native Flatpak tools, a registered binfmt interpreter, and the target SDK/runtime installed with `flatpak install --user --arch=x86_64` (or `aarch64`) — never run Flatpak's namespace tools under emulation. Pass `--arch x64` or `--arch arm64` to the checker and the matching Flatpak architecture to `flatpak run --arch=...`.

Check the installed package against the runtime (not just the SDK), then launch it on a Wayland desktop and exercise streaming, audio, downloads/offline playback, and file chooser portals:

```bash
python3 linux/packaging/check-flatpak.py
```

The check fails on a non-executable entry point or an unresolved bundled ELF dependency. A container without a GPU can use `flatpak run --env=GALLIUM_DRIVER=softpipe com.edde746.plezy` for software-rendered verification; this is not a hardware-decoding or HDR test.

</details>

<details>
<summary>Local checks</summary>

```bash
scripts/ci_checks.sh
```

To install the same pre-commit checks locally:

```bash
scripts/setup_hooks.sh
```

End-to-end tests (Android emulator plus a Dockerized Jellyfin fixture):

```bash
python3 scripts/maestro/run_maestro.py basic
```

</details>

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for development workflow, formatting, tests, and translation guidelines.

## License

Plezy is licensed under [GPL-3.0](LICENSE). The license covers the code, not the Plezy name or logo; forks distributed beyond personal use must follow [TRADEMARKS.md](TRADEMARKS.md).

## Acknowledgments

- Built with [Flutter](https://flutter.dev)
- Supports [Plex Media Server](https://www.plex.tv), [Jellyfin](https://jellyfin.org), and [Emby](https://emby.media)
- Playback powered by [mpv](https://mpv.io) via our [mpv-build](https://github.com/edde746/mpv-build) pipeline (started as a fork of [MPVKit](https://github.com/mpvkit/MPVKit); on Android through its mpv-android library, whose Kotlin/JNI glue descends from [libmpv-android](https://github.com/jarnedemeulemeester/libmpv-android)), Android [ExoPlayer](https://developer.android.com/media/media3/exoplayer), and [libass-android](https://github.com/peerless2012/libass-android)
