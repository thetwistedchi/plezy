import 'dart:async';

import 'package:cached_network_image_ce/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../i18n/retro_strings.dart';
import '../../services/retrowave/upcoming_episodes.dart';
import '../../services/retrowave/upcoming_movies.dart';
import '../../services/settings_service.dart';
import '../../services/base_shared_preferences_service.dart' show Pref;
import '../../theme/mono_tokens.dart';
import '../../utils/media_navigation_helper.dart';
import '../../widgets/app_icon.dart';
import '../../widgets/desktop_app_bar.dart';

/// Fork: movies coming out over the next three months, by day, from Trakt's
/// calendars. [physical]: DVD and Blu-ray; otherwise cinema and streaming.
class UpcomingMoviesScreen extends StatefulWidget {
  const UpcomingMoviesScreen({super.key, this.physical = false});

  final bool physical;

  @override
  State<UpcomingMoviesScreen> createState() => _UpcomingMoviesScreenState();
}

class _UpcomingMoviesScreenState extends State<UpcomingMoviesScreen> {
  final _service = UpcomingMovies.instance;

  // Kept while the app runs.
  static bool _cinema = true;
  static bool _streaming = true;

  bool get _notableOnly => SettingsService.instance.read(SettingsService.upcomingMoviesNotable);

  Pref<bool> get _homePref =>
      widget.physical ? SettingsService.upcomingDiscsOnHome : SettingsService.upcomingMoviesOnHome;

  List<UpcomingMovieRelease> get _releases => widget.physical
      ? const [UpcomingMovieRelease.disc]
      : [if (_cinema) UpcomingMovieRelease.cinema, if (_streaming) UpcomingMovieRelease.streaming];

  Iterable<UpcomingMovieRelease> get _all =>
      widget.physical ? const [UpcomingMovieRelease.disc] : const [UpcomingMovieRelease.cinema, UpcomingMovieRelease.streaming];

  @override
  void initState() {
    super.initState();
    _service.changes.addListener(_changed);
    for (final r in _all) {
      unawaited(_service.load(r));
    }
  }

  @override
  void dispose() {
    _service.changes.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _refresh() {
    for (final r in _all) {
      unawaited(_service.load(r, force: true));
    }
  }

  static IconData _releaseIcon(UpcomingMovieRelease r) => switch (r) {
    UpcomingMovieRelease.cinema => Symbols.theaters_rounded,
    UpcomingMovieRelease.streaming => Symbols.live_tv_rounded,
    UpcomingMovieRelease.disc => Symbols.album_rounded,
  };

  Future<void> _showHidden() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialog) {
          final left = _service.hidden.toList()..sort((a, b) => _service.titleOf(a).compareTo(_service.titleOf(b)));
          return AlertDialog(
            title: Text(RetroStrings.moviesHidden(left.length)),
            content: SizedBox(
              width: 420,
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final id in left)
                    ListTile(
                      title: Text(_service.titleOf(id), maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: TextButton(
                        onPressed: () async {
                          await _service.unhide(id);
                          setDialog(() {});
                        },
                        child: Text(RetroStrings.statsRestore),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text(RetroStrings.close)),
            ],
          );
        },
      ),
    );
  }

  Widget _filters() {
    final hidden = _service.hidden;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (!widget.physical) ...[
            FilterChip(
              avatar: const AppIcon.retro(Symbols.theaters_rounded, size: 18),
              label: Text(RetroStrings.moviesCinema),
              selected: _cinema,
              onSelected: (v) => setState(() => _cinema = v),
            ),
            FilterChip(
              avatar: const AppIcon.retro(Symbols.live_tv_rounded, size: 18),
              label: Text(RetroStrings.moviesStreaming),
              selected: _streaming,
              onSelected: (v) => setState(() => _streaming = v),
            ),
          ],
          FilterChip(
            label: Text(RetroStrings.moviesNotableOnly),
            tooltip: RetroStrings.moviesNotableOnlyHint,
            selected: _notableOnly,
            onSelected: (v) =>
                unawaited(SettingsService.instance.write(SettingsService.upcomingMoviesNotable, v).then((_) => _changed())),
          ),
          if (hidden.isNotEmpty)
            ActionChip(
              avatar: const AppIcon.retro(Symbols.visibility_off_rounded, size: 18),
              label: Text(RetroStrings.moviesHidden(hidden.length)),
              onPressed: () => unawaited(_showHidden()),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mono = tokens(context);
    final theme = Theme.of(context);
    final items = _service.visible(_releases);
    final onHome = SettingsService.instance.read(_homePref);
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          CustomAppBar(
            automaticallyImplyLeading: false,
            title: Text(widget.physical ? RetroStrings.upcomingDiscs : RetroStrings.upcomingMovies),
            actions: [
              // Fork: as a Home row, like Upcoming episodes.
              IconButton(
                tooltip: onHome ? RetroStrings.moviesHomeOff : RetroStrings.moviesHomeOn,
                isSelected: onHome,
                icon: AppIcon.retro(Symbols.home_rounded, fill: onHome ? 1.0 : 0.0),
                onPressed: () =>
                    unawaited(SettingsService.instance.write(_homePref, !onHome).then((_) => _changed())),
              ),
              IconButton(
                tooltip: RetroStrings.upcomingRefresh,
                icon: const AppIcon.retro(Symbols.refresh_rounded),
                onPressed: _refresh,
              ),
            ],
          ),
          SliverToBoxAdapter(child: _filters()),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
              child: Text(RetroStrings.moviesSourceNote, style: TextStyle(color: mono.textMuted, fontSize: 12)),
            ),
          ),
          if (_releases.any(_service.failed.contains))
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 4, 24, 4),
                child: Text(RetroStrings.moviesFailed, style: TextStyle(color: theme.colorScheme.error, fontSize: 13)),
              ),
            ),
          if (items == null)
            const SliverFillRemaining(child: Center(child: CircularProgressIndicator()))
          else if (items.isEmpty)
            SliverFillRemaining(
              child: Center(child: Text(RetroStrings.moviesNone, style: TextStyle(color: mono.textMuted))),
            )
          else
            SliverList.builder(
              itemCount: items.length,
              itemBuilder: (context, i) {
                final m = items[i];
                final newDay = i == 0 || items[i - 1].date != m.date;
                final offset = UpcomingEpisodes.dayOffset(m.date);
                // Today in pink, tomorrow in cyan, as in Upcoming episodes.
                final dayColor = switch (offset) {
                  0 => const Color(0xFFFF2BD0),
                  1 => const Color(0xFF00E5FF),
                  _ => null,
                };
                final media = m.media;
                final poster = media.images?.primaryPoster;
                final reminds = _service.reminds(m);
                final details = [
                  if (!widget.physical) UpcomingMovies.releaseLabel(m.release),
                  ?media.certification,
                  if (media.runtime != null && media.runtime! > 0) '${media.runtime} min',
                  ...?media.genres?.take(3).map((g) => g.isEmpty ? g : g[0].toUpperCase() + g.substring(1)),
                ].where((s) => s.isNotEmpty).join(' · ');
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (newDay)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 20, 24, 6),
                        child: Text(
                          UpcomingEpisodes.dayLabel(m.date),
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: dayColor),
                        ),
                      ),
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 2),
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: SizedBox(
                          width: 40,
                          height: 60,
                          child: poster == null
                              ? ColoredBox(
                                  color: mono.surface,
                                  child: Center(child: AppIcon.retro(_releaseIcon(m.release), size: 20)),
                                )
                              : CachedNetworkImage(imageUrl: poster, fit: BoxFit.cover),
                        ),
                      ),
                      title: Text(media.year == null ? media.title ?? '' : '${media.title} (${media.year})'),
                      subtitle: details.isEmpty ? null : Text(details, maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!widget.physical)
                            Tooltip(
                              message: UpcomingMovies.releaseLabel(m.release),
                              child: AppIcon.retro(_releaseIcon(m.release), size: 20),
                            ),
                          const SizedBox(width: 8),
                          // Fork: a notification on the release day.
                          IconButton(
                            tooltip: reminds ? RetroStrings.moviesRemindOff : RetroStrings.moviesRemind,
                            isSelected: reminds,
                            icon: AppIcon.retro(
                              reminds ? Symbols.notifications_active_rounded : Symbols.notifications_rounded,
                              size: 20,
                              fill: reminds ? 1.0 : 0.0,
                            ),
                            onPressed: () => unawaited(_service.setReminder(m, !reminds)),
                          ),
                          IconButton(
                            tooltip: RetroStrings.moviesHide,
                            icon: const AppIcon.retro(Symbols.visibility_off_rounded, size: 20),
                            onPressed: () => unawaited(_service.hide(m)),
                          ),
                        ],
                      ),
                      onTap: () => unawaited(navigateToMediaItem(context, m.item)),
                    ),
                  ],
                );
              },
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }
}
