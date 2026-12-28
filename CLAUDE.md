# Plezy Retrowave (fork of Plezy)

Branch `retrowave`, repo thetwistedchi/plezy. Fork code is marked with `// Fork:` comments.

## Usability first

Think about usability whenever a new function or the view of a page is designed or changed, on every
platform it runs on: few, clear steps; the right control for the input (mouse, touch, TV remote: one
focus stop per item, visible selection, Back behaves as expected, nothing hidden that the remote can't
reach); a consistent look with the rest of the page; sensible defaults; only options that apply there.

## Before every push

1. `python3 tools/fork_check.py` must say OK. It catches the mistakes that broke releases before:
   undeclared packages, duplicate strings, icon aliases in the glyph map, static/instance name clashes,
   missing release notes. The release script runs it too.
2. Go through the checklist below for what the change touched. Flutter isn't available in the agent
   sandbox, so `flutter analyze` only runs on the user's PC (release script); these are the errors it found.

## Checklist (recurring analyze errors in this fork)

- **Packages**: use the names in `pubspec.yaml`, and a package used in `lib/` must be under `dependencies`, not `dev_dependencies` (`cached_network_image_ce`, not `cached_network_image`).
  Copy the import line from an existing file that uses the package.
- **Strings** (`RetroStrings`, `YtStrings`): grep the name before adding a getter; it may exist already
  (e.g. `yesterday`, `today`, `close`).
- **Icons in `retro_glyphs.dart`**: Material Symbols has aliases (`theaters` == `local_movies`, both e8da).
  Check `tools/material_symbols_rounded.codepoints` before adding a key.
- **Names**: no static and instance member with the same name in a class, and no member name that a
  mixin/part of the same class already uses (`_visibleItems` clash in DiscoverProvider).
- **Types from prefs**: write the type when combining a pref read with `??` (`final bool x = a ?? read(...)`).
- **Futures**: `return await` inside `try` blocks; `unawaited(...)` for fire-and-forget (also a
  `Map.remove` that returns a future: `?.ignore()`); never let a future's `whenComplete` wait on
  itself (block body, not `() => map.remove(key)`; the fork check flags it).
- **Nullable fields**: `MediaItem.title` is `String?`; check the type before passing a field on.
- **Imports**: don't import a file that another import already re-exports (`unnecessary_import`); remove
  imports a change made unused.
- **Classes**: a `const` constructor can't have `late` fields; keep `@override` on overrides only.
- **mpv audio filters** (`af`): mpv refuses the whole chain over one filter the platform's build lacks. Windows has all;
  Android has `acompressor`, `aeval`, `alimiter`, `aresample`, `equalizer`, `loudnorm`; the macOS build has `equalizer`
  and `pan` but no compressor or limiter. Android is pinned to a newer mpv-build than the others for this
  (`mpv-build.lock.json`, android only).
- **Enums**: a new value (e.g. `NavigationTabId`) needs every exhaustive `switch` updated
  (`main_screen.dart` `_buildScreenSlot`, `side_navigation_rail.dart` focus key switch).
- **if-case in collections**: `if (a && x case final y)` matches the whole `a && x` (a bool); compute
  the value in a variable first.
- **Doc comments**: no `<...>` in `///` comments (read as HTML).
- **New settings**: add the pref to the backup list in `settings_service.dart` (the fork check flags a missing one).
  Show a setting only on the platforms where it does something (same guard as the feature, e.g.
  `YouTubeWebView.isSupported` for the in-app YouTube player, `Platform.isWindows` for WebView2 options).
- **Days**: `calendarDaysBetween` (`lib/utils/calendar_days.dart`) for "how many days apart", and
  `DateTime(y, m, d + n)` to step by days; `difference().inDays` and `Duration(days: n)` are off by one
  across a clock change.
- **Formatting**: every file is `dart format` clean (page width 120); keep it that way.
- **Context**: no `BuildContext` use after an `await` without a `mounted` check.
- **Extensions on State** (e.g. `media_detail/*.dart` parts): no `setState`; use the class's wrapper (`_setDetailState`).

## Releases

- Version in `lib/retrowave_version.dart`; bump only when the user says which version.
- Release notes in `release-notes/<version>.md`: for a neutral user, no build/CI changes and no
  diagnostic or log changes made for the developer. Changes after a published version go to
  `release-notes/next.md` (check the tag with `git ls-remote --tags gh`).
- README lists bigger features only; update "Current version".
- Publish: `git pull`, then `powershell -ExecutionPolicy Bypass -File .\windows\release.ps1`
  (test build: add `-SkipAndroid -NoPublish`).
