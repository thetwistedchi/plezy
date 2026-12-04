import 'dart:async';

import 'package:cached_network_image_ce/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../i18n/retro_strings.dart';
import '../../services/retrowave/upcoming_episodes.dart';
import '../../services/retrowave/upcoming_movies.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/media_navigation_helper.dart';
import '../../widgets/app_icon.dart';
import '../../widgets/desktop_app_bar.dart';

/// Fork: movies coming out over the next three months, by day, from Trakt's
/// calendars. [physical]: DVD and Blu-ray; otherwise cinema and streaming.
class UpcomingMoviesScreen extends StatefulWidget {
  const UpcomingMoviesScreen({super.key, this.physical = false});

  final bool physical;

  static Future<void> open(BuildContext context, {bool physical = false}) => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => UpcomingMoviesScreen(physical: physical)),
  );

  @override
  State<UpcomingMoviesScreen> createState() => _UpcomingMoviesScreenState();
}

class _UpcomingMoviesScreenState extends State<UpcomingMoviesScreen> {
  final _service = UpcomingMovies.instance;

  // Kept while the app runs.
  static bool _cinema = true;
  static bool _streaming = true;
  static bool _notableOnly = true;

  List<UpcomingMovieRelease> get _releases => widget.physical
      ? const [UpcomingMovieRelease.disc]
      : [if (_cinema) UpcomingMovieRelease.cinema, if (_streaming) UpcomingMovieRelease.streaming];

  Iterable<UpcomingMovieRelease> get _all =>
      widget.physical ? const [UpcomingMovieRelease.disc] : const [UpcomingMovieRelease.cinema, UpcomingMovieRelease.streaming];

  @override
  void initState() {
    super.initState();
    for (final r in _all) {
      _service.listFor(r).addListener(_changed);
      unawaited(_service.load(r));
    }
  }

  @override
  void dispose() {
    for (final r in _all) {
      _service.listFor(r).removeListener(_changed);
    }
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

  /// The chosen releases merged by day, or null while the first load runs.
  List<UpcomingMovie>? get _items {
    final lists = [for (final r in _releases) _service.listFor(r).value];
    if (lists.isNotEmpty && lists.every((l) => l == null)) return null;
    final items = [
      for (final l in lists)
        for (final m in l ?? const <UpcomingMovie>[])
          if (!_notableOnly || m.isNotable) m,
    ];
    items.sort((a, b) {
      final d = a.date.compareTo(b.date);
      return d != 0 ? d : (b.media.votes ?? 0).compareTo(a.media.votes ?? 0);
    });
    return items;
  }

  static String _releaseLabel(UpcomingMovieRelease r) => switch (r) {
    UpcomingMovieRelease.cinema => RetroStrings.moviesCinema,
    UpcomingMovieRelease.streaming => RetroStrings.moviesStreaming,
    UpcomingMovieRelease.disc => RetroStrings.moviesDisc,
  };

  static IconData _releaseIcon(UpcomingMovieRelease r) => switch (r) {
    UpcomingMovieRelease.cinema => Symbols.theaters_rounded,
    UpcomingMovieRelease.streaming => Symbols.live_tv_rounded,
    UpcomingMovieRelease.disc => Symbols.album_rounded,
  };

  Widget _filters() => Padding(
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
          onSelected: (v) => setState(() => _notableOnly = v),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final mono = tokens(context);
    final theme = Theme.of(context);
    final items = _items;
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          CustomAppBar(
            title: Text(widget.physical ? RetroStrings.upcomingDiscs : RetroStrings.upcomingMovies),
            actions: [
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
                child: Text(
                  RetroStrings.moviesFailed,
                  style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 13),
                ),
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
                final dayColor = switch (offset) {
                  0 => const Color(0xFFFF2BD0),
                  1 => const Color(0xFF00E5FF),
                  _ => null,
                };
                final media = m.media;
                final poster = media.images?.primaryPoster;
                final details = [
                  if (!widget.physical) _releaseLabel(m.release),
                  ?media.certification,
                  if (media.runtime != null && media.runtime! > 0) '${media.runtime} min',
                  ...?media.genres?.take(3).map((g) => g[0].toUpperCase() + g.substring(1)),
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
                      trailing: widget.physical
                          ? null
                          : Tooltip(
                              message: _releaseLabel(m.release),
                              child: AppIcon.retro(_releaseIcon(m.release), size: 20),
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
