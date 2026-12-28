import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../i18n/retro_strings.dart';
import '../../media/catalog_item_ref.dart';
import '../../media/ids.dart';
import '../../media/media_server_client.dart';
import '../../providers/libraries_provider.dart';
import '../../services/retrowave/upcoming_episodes.dart';
import '../../services/settings_service.dart';
import '../../media/media_kind.dart';
import '../../utils/media_navigation_helper.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/provider_extensions.dart';
import '../../widgets/app_icon.dart';
import '../../widgets/desktop_app_bar.dart';

/// Fork: the next episodes of every show in your TV libraries, with air
/// dates from TVmaze. No account or key needed. Opened from the libraries
/// list; the same scan feeds the Upcoming row on Home.
class UpcomingEpisodesScreen extends StatefulWidget {
  const UpcomingEpisodesScreen({super.key, this.embedded = false});

  /// Inside the libraries page (its app bar has the title and refresh):
  /// no own page, app bar or Check again button.
  final bool embedded;

  @override
  State<UpcomingEpisodesScreen> createState() => UpcomingEpisodesScreenState();
}

class UpcomingEpisodesScreenState extends State<UpcomingEpisodesScreen> {
  final _service = UpcomingEpisodes.instance;

  @override
  void initState() {
    super.initState();
    _service.all.addListener(_changed);
    _service.allProgress.addListener(_changed);
    _service.reminderChanges.addListener(_changed);
    _scan();
  }

  /// Checks every show (and the Trakt calendar) again now.
  void refresh() => _scan(force: true);

  void _scan({bool force = false}) {
    final libraries = context.read<LibrariesProvider>().libraries;
    MediaServerClient? clientFor(String serverId) => context.tryGetMediaClientForServer(ServerId(serverId));
    unawaited(_service.refreshAll(libraries, clientFor, force: force));
  }

  /// Fork: which servers Upcoming reads.
  Widget _serverFilter() {
    final servers = <String, String>{
      for (final l in context.read<LibrariesProvider>().libraries)
        if (l.kind == MediaKind.show && l.serverId != null) l.serverId!: l.serverName ?? l.serverId!,
    };
    final svc = SettingsService.instance;
    final hidden = _service.hidden;
    final off = svc.read(SettingsService.upcomingServersOff).toSet();
    final keepDays = svc.read(SettingsService.upcomingKeepAiredDays);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (servers.length > 1)
            for (final e in servers.entries)
              FilterChip(
                label: Text(e.value),
                selected: !off.contains(e.key),
                onSelected: (on) async {
                  final next = {...off};
                  on ? next.remove(e.key) : next.add(e.key);
                  await svc.write(SettingsService.upcomingServersOff, next.toList());
                  if (mounted) {
                    setState(() {});
                    _scan(force: true);
                  }
                },
              ),
          // Fork: how long aired episodes stay listed.
          PopupMenuButton<int>(
            tooltip: RetroStrings.aired,
            initialValue: keepDays,
            onSelected: (days) async {
              await svc.write(SettingsService.upcomingKeepAiredDays, days);
              _service.pruneAired();
              if (mounted) setState(() {});
            },
            itemBuilder: (_) => [
              for (final d in RetroStrings.upcomingKeepChoices)
                CheckedPopupMenuItem(value: d, checked: d == keepDays, child: Text(RetroStrings.upcomingKeepAired(d))),
            ],
            child: IgnorePointer(
              child: ActionChip(
                avatar: const AppIcon.retro(Symbols.history_rounded, size: 18),
                label: Text(RetroStrings.upcomingKeepAired(keepDays)),
                onPressed: () {},
              ),
            ),
          ),
          // Fork: list or week calendar (wide screens).
          if (MediaQuery.sizeOf(context).width >= 720)
            ActionChip(
              avatar: AppIcon.retro(
                svc.read(SettingsService.upcomingCalendar)
                    ? Symbols.view_list_rounded
                    : Symbols.calendar_view_week_rounded,
                size: 18,
              ),
              label: Text(
                svc.read(SettingsService.upcomingCalendar)
                    ? RetroStrings.upcomingAsList
                    : RetroStrings.upcomingAsCalendar,
              ),
              onPressed: () async {
                await svc.write(SettingsService.upcomingCalendar, !svc.read(SettingsService.upcomingCalendar));
                if (mounted) setState(() {});
              },
            ),
          if (hidden.isNotEmpty)
            ActionChip(
              avatar: const AppIcon.retro(Symbols.visibility_off_rounded, size: 18),
              label: Text(RetroStrings.upcomingHidden(hidden.length)),
              onPressed: () => unawaited(_showHidden()),
            ),
        ],
      ),
    );
  }

  Future<void> _showHidden() async {
    final keys = _service.hidden.toList();
    final titles = {for (final k in keys) k: await _service.hiddenTitle(k)};
    if (!mounted) return;
    var changed = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialog) {
          final left = _service.hidden.toList()..sort((a, b) => (titles[a] ?? a).compareTo(titles[b] ?? b));
          return AlertDialog(
            title: Text(RetroStrings.upcomingHidden(left.length)),
            content: SizedBox(
              width: 420,
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final key in left)
                    ListTile(
                      title: Text(titles[key] ?? key, maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: TextButton(
                        onPressed: () async {
                          await _service.unhide(key);
                          changed = true;
                          setDialog(() {});
                        },
                        child: Text(RetroStrings.statsRestore),
                      ),
                    ),
                ],
              ),
            ),
            actions: [TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text(RetroStrings.close))],
          );
        },
      ),
    );
    if (!mounted) return;
    setState(() {});
    if (changed) _scan(force: true);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// Fork: the episodes in a week grid (Monday to Sunday), from the week of
  /// the first one to the week of the last; today stands out.
  Widget _calendar(BuildContext context, List<UpcomingEpisode> items) {
    final mono = tokens(context);
    final theme = Theme.of(context);
    DateTime day(DateTime t) => DateTime(t.year, t.month, t.day);
    final byDay = <DateTime, List<UpcomingEpisode>>{};
    for (final e in items) {
      (byDay[day(e.airs.toLocal())] ??= []).add(e);
    }
    final first = day(items.first.airs.toLocal());
    final last = day(items.last.airs.toLocal());
    // By date, not by adding 24 hours: weeks with a clock change stay aligned.
    var weekStart = DateTime(first.year, first.month, first.day - (first.weekday - 1));
    final today = day(DateTime.now());
    final weeks = <Widget>[];
    while (!weekStart.isAfter(last)) {
      final start = weekStart;
      weeks.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < 7; i++)
                  Expanded(
                    child: Builder(
                      builder: (context) {
                        final date = DateTime(start.year, start.month, start.day + i);
                        final isToday = date == today;
                        final episodes = byDay[date] ?? const <UpcomingEpisode>[];
                        return Container(
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          padding: const EdgeInsets.all(8),
                          constraints: const BoxConstraints(minHeight: 90),
                          decoration: BoxDecoration(
                            color: mono.surface.withValues(alpha: date.isBefore(today) ? 0.35 : 0.8),
                            borderRadius: BorderRadius.circular(mono.radiusSm),
                            border: Border.all(color: isToday ? const Color(0xFFFF2BD0) : mono.outline),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${RetroStrings.weekdayShort(date.weekday)} ${date.day}.${date.month}.',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: isToday ? const Color(0xFFFF2BD0) : mono.textMuted,
                                ),
                              ),
                              const SizedBox(height: 6),
                              for (final e in episodes)
                                InkWell(
                                  borderRadius: BorderRadius.circular(4),
                                  onTap: () => unawaited(navigateToMediaItem(context, e.show)),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 3),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          e.show.title ?? '',
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                        ),
                                        Text(e.code, style: TextStyle(fontSize: 11, color: mono.textMuted)),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      weekStart = DateTime(start.year, start.month, start.day + 7);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(21, 8, 21, 0),
      child: Column(children: weeks),
    );
  }

  @override
  void dispose() {
    _service.all.removeListener(_changed);
    _service.allProgress.removeListener(_changed);
    _service.reminderChanges.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mono = tokens(context);
    final theme = Theme.of(context);
    final items = _service.all.value;
    final view = CustomScrollView(
      slivers: [
        if (!widget.embedded)
          CustomAppBar(
            title: Text(RetroStrings.upcomingEpisodes),
            actions: [
              // Fork: checks every show (and the Trakt calendar) again now.
              IconButton(
                tooltip: RetroStrings.upcomingRefresh,
                icon: const AppIcon.retro(Symbols.refresh_rounded),
                onPressed: _service.allProgress.value != null ? null : () => _scan(force: true),
              ),
            ],
          ),
        SliverToBoxAdapter(child: _serverFilter()),
        if (_service.allProgress.value case final progress?)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 4),
              child: Text(
                RetroStrings.upcomingChecking(progress.done, progress.total),
                style: TextStyle(color: mono.textMuted),
              ),
            ),
          ),
        if (items == null)
          const SliverFillRemaining(child: Center(child: CircularProgressIndicator()))
        else if (items.isEmpty)
          SliverFillRemaining(
            child: Center(
              child: Text(RetroStrings.upcomingNone, style: TextStyle(color: mono.textMuted)),
            ),
          )
        else if (SettingsService.instance.read(SettingsService.upcomingCalendar) &&
            MediaQuery.sizeOf(context).width >= 720)
          SliverToBoxAdapter(child: _calendar(context, items))
        else
          SliverList.builder(
            itemCount: items.length,
            itemBuilder: (context, i) {
              final e = items[i];
              final newDay =
                  i == 0 || UpcomingEpisodes.dayLabel(items[i - 1].airs) != UpcomingEpisodes.dayLabel(e.airs);
              final code = e.code;
              final offset = UpcomingEpisodes.dayOffset(e.airs);
              final reminds = _service.reminds(e.show);
              // Fork: today in pink, tomorrow in cyan, aired days muted.
              final dayColor = switch (offset) {
                0 => const Color(0xFFFF2BD0),
                1 => const Color(0xFF00E5FF),
                < 0 => mono.textMuted,
                _ => null,
              };
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (newDay)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 20, 24, 6),
                      child: Text(
                        offset < 0
                            ? '${RetroStrings.aired} · ${UpcomingEpisodes.dayLabel(e.airs)}'
                            : UpcomingEpisodes.dayLabel(e.airs),
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: dayColor),
                      ),
                    ),
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                    title: Text(e.show.title ?? ''),
                    onTap: () => unawaited(navigateToMediaItem(context, e.show)),
                    // A show in no library, from the Trakt calendar.
                    subtitle: Text(
                      [
                        code,
                        ?e.name,
                        ?e.network,
                        if (e.show.isCatalogItem) 'Trakt',
                      ].where((s) => s.isNotEmpty).join(' · '),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          e.hasAired
                              ? RetroStrings.aired
                              : '${e.airs.hour.toString().padLeft(2, '0')}:${e.airs.minute.toString().padLeft(2, '0')}',
                          style: TextStyle(color: mono.textMuted),
                        ),
                        const SizedBox(width: 8),
                        // Fork: be reminded when new episodes of the show air.
                        IconButton(
                          tooltip: reminds ? RetroStrings.upcomingRemindOff : RetroStrings.upcomingRemind,
                          isSelected: reminds,
                          icon: AppIcon.retro(
                            reminds ? Symbols.notifications_active_rounded : Symbols.notifications_rounded,
                            size: 20,
                            fill: reminds ? 1.0 : 0.0,
                          ),
                          onPressed: () => unawaited(_service.setReminder(e.show, !reminds)),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
    return widget.embedded ? view : Scaffold(body: view);
  }
}
