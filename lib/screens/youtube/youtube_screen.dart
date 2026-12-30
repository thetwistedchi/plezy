import 'dart:async';
import 'dart:io' show Platform;

import 'package:cached_network_image_ce/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../mixins/refreshable.dart';
import '../../focus/dpad_select_long_press_controller.dart';
import '../../utils/platform_detector.dart';
import '../../focus/key_event_utils.dart';
import '../../services/settings_service.dart';
import '../../services/youtube/youtube_auth.dart';
import '../../services/youtube/youtube_channels.dart';
import '../../services/youtube/youtube_extras.dart';
import '../../services/youtube/youtube_hype.dart';
import '../../services/youtube/youtube_service.dart';
import '../../services/youtube/youtube_settings.dart';
import '../../services/youtube/youtube_tv_account.dart';
import '../../services/youtube/youtube_watchlist.dart';
import '../../services/youtube/youtube_account_history.dart';
import '../../services/youtube/youtube_account_watch_later.dart';
import '../../services/youtube/youtube_player_host.dart';
import '../../services/youtube/youtube_recommended.dart';
import '../../services/youtube/youtube_webview.dart';
import '../../theme/mono_tokens.dart';
import '../../theme/player_style.dart';
import '../../widgets/app_icon.dart';
import '../../widgets/frosted_bar.dart' show frostedBarEdge;
import 'youtube_channel_screen.dart';
import 'youtube_channels_screen.dart';
import 'youtube_guide_screen.dart';
import 'youtube_player_screen.dart';
import 'youtube_playlist_screen.dart';
import 'youtube_resume.dart';
import 'youtube_settings_screen.dart';
import 'youtube_tv_sign_in_dialog.dart';
import '../../services/youtube/yt_dlp_tool.dart';
import 'youtube_download_action.dart';
import 'youtube_strings.dart';
import 'youtube_watch_later_action.dart';
import 'youtube_channel_groups_bar.dart';
import '../../services/youtube/youtube_categories.dart';
import '../../services/youtube/youtube_channel_groups.dart';
import 'youtube_routes.dart';
import 'youtube_notifications_button.dart';
import 'youtube_play_all.dart';
import '../../services/youtube/youtube_notification_history.dart';
import '../../theme/retrowave_colors.dart';
import '../../utils/dialogs.dart';

/// The YouTube tab: newest uploads of the signed-in user's subscriptions.
class YouTubeScreen extends StatefulWidget {
  const YouTubeScreen({super.key});

  @override
  State<YouTubeScreen> createState() => _YouTubeScreenState();
}

enum _YtView { subscriptions, watchlist, accountWatchLater, history, hype }

class _YouTubeScreenState extends State<YouTubeScreen> with FocusableTab {
  final _settings = YouTubeSettings.instance;
  final _service = YouTubeService.instance;
  final _accountWatchLater = YouTubeAccountWatchLater.instance;
  final _history = YouTubeAccountHistory.instance;
  final _hype = YouTubeHype.instance;
  final _watchlist = YouTubeWatchlist.instance;
  _YtView _view = _YtView.subscriptions;
  YouTubeSort _sort = YouTubeSort.newest;
  YouTubeFilter _filter = YouTubeFilter.all;
  String? _group;
  bool _wasSignedIn = false;

  // Fork: public YouTube search shown in place of the feed.
  final _searchController = TextEditingController();
  String? _query;
  List<YouTubeVideo>? _results;
  int _searchGeneration = 0;

  // Fork: "Keep top bar visible".
  final Listenable _pinTopBar = SettingsService.instance.listenable(SettingsService.pinTopBar);

  void _onPinTopBarChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _settings.addListener(_onSettingsChanged);
    _appLifecycle = AppLifecycleListener(
      onResume: () {
        if (_inView) _syncWithAccount();
      },
    );
    _pinTopBar.addListener(_onPinTopBarChanged);
    YouTubeChannels.instance.addListener(_onSettingsChanged);
    YouTubeChannelGroups.instance.addListener(_onGroupsChanged);
    unawaited(
      Future.wait([_settings.load(), YouTubeChannels.instance.load(), YouTubeTvAccount.instance.load()]).then((_) {
        _onSettingsChanged();
        // Fork: signed in with a code but nothing followed yet: take the
        // account's subscriptions (once per app run).
        final tv = YouTubeTvAccount.instance;
        if (tv.isSignedIn && YouTubeChannels.instance.isEmpty && !_tvImportTried) {
          _tvImportTried = true;
          unawaited(tv.syncSubscriptions(force: true));
        }
        unawaited(YouTubeWebView.syncBothWays());
      }),
    );
    // Fork: Android loads the player page ahead, so videos start faster.
    unawaited(YouTubePlayerHost.instance.prewarm());
    unawaited(_watchlist.load());
    unawaited(_accountWatchLater.load());
    unawaited(_history.load());
    // Fork: markers compare against the previous visit; this visit is
    // stamped right away, as the feed screen may never be disposed.
    unawaited(
      _settings.load().then((_) {
        _feedSeenAtOnOpen = _settings.feedSeenAt;
        unawaited(_settings.markFeedSeen());
        if (mounted) setState(() {});
      }),
    );
    unawaited(YouTubeNotificationHistory.instance.load());
    YouTubeNotifier.onOpen = (video) {
      if (mounted) unawaited(YouTubePlayerScreen.open(context, [video]));
    };
  }

  @override
  void dispose() {
    _settings.removeListener(_onSettingsChanged);
    _appLifecycle.dispose();
    _pinTopBar.removeListener(_onPinTopBarChanged);
    YouTubeChannels.instance.removeListener(_onSettingsChanged);
    YouTubeChannelGroups.instance.removeListener(_onGroupsChanged);
    _bodyFocus.dispose();
    for (final node in _viewFocus.values) {
      node.dispose();
    }
    _searchController.dispose();
    super.dispose();
  }

  int _channelCount = 0;

  // Fork: where focus lands when the tab is entered from the side menu
  // (TV): the first video (Recommended first), else the first button of
  // the page, else the Subscriptions chip.
  final _bodyFocus = FocusNode(skipTraversal: true, canRequestFocus: false, debugLabel: 'yt-body');

  /// Fork: one focus node per view chip, so Back from a view returns the
  /// selection to the chip that opened it.
  final Map<_YtView, FocusNode> _viewFocus = {
    for (final view in _YtView.values) view: FocusNode(debugLabel: 'yt-view-${view.name}'),
  };
  FocusNode get _firstViewFocus => _viewFocus[_YtView.subscriptions]!;

  /// Back from Watchlist, Watch later, History or Hype: Subscriptions again, with
  /// the selection on the chip of the view that was open.
  void _backToSubscriptions() {
    final from = _view;
    setState(() => _view = _YtView.subscriptions);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final node = _viewFocus[from];
      if (mounted && node != null && node.context != null) node.requestFocus();
    });
  }

  @override
  void focusActiveTabIfReady() {
    _focusInto(attempt: 0, from: FocusManager.instance.primaryFocus);
    _syncWithAccount();
  }

  /// Fork: the page comes into view: positions from other devices (at most
  /// once a minute, the long history every 20 minutes), and what this one
  /// watched but couldn't send yet.
  void _syncWithAccount() => unawaited(YouTubeWebView.syncBothWays());

  /// Fork: in view: this tab is chosen and no page covers it.
  bool _inView = true;
  late final AppLifecycleListener _appLifecycle;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inView = TickerMode.valuesOf(context).enabled;
    if (inView && !_inView) _syncWithAccount();
    _inView = inView;
  }

  /// Fork: tries again for a few seconds while the page is still loading
  /// (nothing to select yet on the first visit).
  void _focusInto({required int attempt, FocusNode? from}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Already inside, or the user moved on meanwhile: leave the focus be.
      final now = FocusManager.instance.primaryFocus;
      if (_bodyFocus.hasFocus || (attempt > 0 && now != from)) return;
      FocusNode? first({bool videoOnly = false}) {
        for (final node in _bodyFocus.descendants) {
          final context = node.context;
          if (!node.canRequestFocus || node.skipTraversal || context == null) continue;
          if (node is FocusScopeNode) continue;
          if (videoOnly && context.findAncestorWidgetOfExactType<_VideoCard>() == null) continue;
          return node;
        }
        return null;
      }

      final video = first(videoOnly: true);
      // While the feed loads, wait a little for a video before settling for
      // the Subscriptions chip.
      if (video == null && attempt < 8 && (_service.isLoading || !_settings.isLoaded)) {
        Future<void>.delayed(const Duration(milliseconds: 250), () => _focusInto(attempt: attempt + 1, from: now));
        return;
      }
      final target = video ?? (_firstViewFocus.context != null ? _firstViewFocus : null) ?? first();
      if (target == null) {
        if (attempt < 12) {
          Future<void>.delayed(const Duration(milliseconds: 250), () => _focusInto(attempt: attempt + 1, from: now));
        }
        return;
      }
      target.requestFocus();
    });
  }

  static bool _tvImportTried = false;

  void _onGroupsChanged() {
    if (mounted) setState(() {});
  }

  void _onSettingsChanged() {
    if (!_settings.isLoaded || !YouTubeChannels.instance.isLoaded) return;
    final signedIn = _settings.isSignedIn;
    final channels = YouTubeChannels.instance.channels.length;
    final available = YouTubeService.isAvailable;
    if (available && (signedIn != _wasSignedIn || channels != _channelCount)) {
      _service.ensureStarted();
      if ((channels != _channelCount && _channelCount > 0) || (signedIn && !_wasSignedIn)) {
        unawaited(_service.refresh(reloadSubscriptions: true));
      }
    }
    if (!available) _service.clear();
    _wasSignedIn = signedIn;
    _channelCount = channels;
  }

  ({YouTubeVideo video, ({double position, double duration}) progress})? _resumeVideo() => youTubeResumeCandidate();

  void _openChannels() {
    Navigator.of(context).push(ytRoute<void>('channels', (_) => const YouTubeChannelsScreen()));
  }

  void _openGuide() {
    Navigator.of(context).push(ytRoute<void>('settings', (_) => const YouTubeGuideScreen()));
  }

  /// Fork: opens the settings, at [page] when given.
  void _openSettings([YouTubeSettingsPage? page]) => unawaited(YouTubeSettingsScreen.open(context, page));

  Future<void> _search(String text) async {
    final query = text.trim();
    if (query.isEmpty) return _clearSearch();
    final generation = ++_searchGeneration;
    setState(() {
      _query = query;
      _results = null;
    });
    final results = await _service.search(query);
    if (!mounted || generation != _searchGeneration) return;
    setState(() => _results = results.where((v) => !_settings.isMuted(v.channelId, v.channelTitle)).toList());
  }

  /// Fork: search on Android: a dialog, opened from the top bar.
  Future<void> _openSearchDialog() async {
    final controller = TextEditingController(text: _query ?? '');
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(YtStrings.search),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: controller,
            autofocus: true,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: YtStrings.search,
              prefixIcon: const AppIcon(Symbols.search_rounded, size: 20),
            ),
            onSubmitted: (v) => Navigator.of(context).pop(v),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: Text(MaterialLocalizations.of(context).searchFieldLabel),
          ),
        ],
      ),
    );
    controller.dispose();
    if (text == null || !mounted) return;
    _searchController.text = text;
    await _search(text);
  }

  /// Fork: a chip showing the current choice; OK opens the choices.
  Widget _choiceChip<T>({
    required IconData icon,
    required T value,
    required Map<T, String> options,
    required ValueChanged<T> onSelected,
  }) {
    return ActionChip(
      avatar: AppIcon(icon, size: 18),
      label: Text(options[value] ?? ''),
      onPressed: () async {
        final picked = await _pickFrom(options, value);
        if (picked != null && mounted) onSelected(picked);
      },
    );
  }

  Future<T?> _pickFrom<T>(Map<T, String> options, T current, {String? title}) => showDialog<T>(
    context: context,
    builder: (context) => SimpleDialog(
      title: title == null ? null : Text(title),
      children: [
        for (final e in options.entries)
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(e.key),
            child: Row(
              children: [
                SizedBox(width: 28, child: e.key == current ? const AppIcon(Symbols.check_rounded, size: 18) : null),
                Text(e.value),
              ],
            ),
          ),
      ],
    ),
  );

  /// The views shown in the switch.
  List<_YtView> get _views => [
    _YtView.subscriptions,
    _YtView.watchlist,
    if (_hasAccountLists) ...[_YtView.accountWatchLater, _YtView.history, _YtView.hype],
  ];

  String _viewLabel(_YtView view) => switch (view) {
    _YtView.subscriptions => YtStrings.subscriptions,
    _YtView.watchlist => YtStrings.watchlistCount(_watchlist.length),
    _YtView.accountWatchLater => YtStrings.accountWatchLaterCount(_accountWatchLater.length),
    _YtView.history => YtStrings.history,
    _YtView.hype => YtStrings.hype,
  };

  void _selectView(_YtView view) {
    final hadFocus = _bodyFocus.hasFocus;
    setState(() => _view = view);
    // Read again when opened and older than a few minutes.
    if (view == _YtView.history && _history.stale) unawaited(_refreshHistory());
    if (view == _YtView.hype && _hype.stale) unawaited(_refreshHype());
    // Fork: the chip that was selected is gone with the view switch; the
    // selection moves to the view's first entry (else its first button), so
    // the remote's Back still comes back here.
    if (hadFocus && view != _YtView.subscriptions) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _view != view) return;
        FocusNode? firstEntry;
        FocusNode? firstAny;
        for (final node in _bodyFocus.descendants) {
          final context = node.context;
          if (!node.canRequestFocus || node.skipTraversal || context == null || node is FocusScopeNode) continue;
          firstAny ??= node;
          if (context.findAncestorWidgetOfExactType<_HistoryRow>() != null ||
              context.findAncestorWidgetOfExactType<_WatchlistRow>() != null ||
              context.findAncestorWidgetOfExactType<_SavedPlaylistRow>() != null ||
              context.findAncestorWidgetOfExactType<_VideoCard>() != null) {
            firstEntry = node;
            break;
          }
        }
        (firstEntry ?? firstAny)?.requestFocus();
      });
    }
  }

  /// Fork: Android's "more" menu for the top bar's less used actions.
  Widget _moreMenu() {
    return PopupMenuButton<String>(
      tooltip: YtStrings.more,
      icon: const AppIcon.retro(Symbols.more_vert_rounded),
      onSelected: (action) async {
        switch (action) {
          case 'length':
            final picked = await _pickFrom(
              {for (final m in YouTubeSettings.minMinutesChoices) m: YtStrings.minLengthLabel(m)},
              _settings.minMinutes,
              title: YtStrings.minLength,
            );
            if (picked != null) unawaited(_settings.setMinMinutes(picked));
          case 'history':
            await _syncHistoryNow();
          case 'playlists':
            await _showMyPlaylists();
          case 'channels':
            _openChannels();
          case 'guide':
            _openGuide();
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'length',
          child: Text(
            _settings.minMinutes == 0
                ? YtStrings.minLength
                : '${YtStrings.minLength}: ${YtStrings.minLengthLabel(_settings.minMinutes)}',
          ),
        ),
        if (_settings.syncHistory) PopupMenuItem(value: 'history', child: Text(YtStrings.syncHistoryButton)),
        PopupMenuItem(value: 'playlists', child: Text(YtStrings.myPlaylists)),
        PopupMenuItem(value: 'channels', child: Text(YtStrings.addChannels)),
        PopupMenuItem(value: 'guide', child: Text(YtStrings.guide)),
      ],
    );
  }

  void _clearSearch() {
    _searchGeneration++;
    _searchController.clear();
    setState(() {
      _query = null;
      _results = null;
    });
  }

  Widget _searchField(BuildContext context) {
    final mono = tokens(context);
    return SizedBox(
      width: _smallPills ? 200 : 280,
      height: _smallPills ? 30 : 40,
      child: TextField(
        controller: _searchController,
        style: _smallPills ? const TextStyle(fontSize: 13) : null,
        textInputAction: TextInputAction.search,
        onSubmitted: (q) => unawaited(_search(q)),
        decoration: InputDecoration(
          isDense: true,
          hintText: YtStrings.search,
          prefixIcon: const AppIcon(Symbols.search_rounded, size: 20),
          suffixIcon: _query == null
              ? null
              : IconButton(
                  tooltip: YtStrings.clearSearch,
                  onPressed: _clearSearch,
                  icon: const AppIcon(Symbols.close_rounded, size: 18),
                ),
          filled: true,
          fillColor: Color.lerp(mono.surface, Colors.white, 0.07),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(20),
            borderSide: BorderSide(color: mono.outline),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(20),
            borderSide: BorderSide(color: mono.outline),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(20),
            borderSide: BorderSide(color: playerActiveColor(context)),
          ),
        ),
      ),
    );
  }

  // Fork: from Continue watching, a video last played in a playlist goes on
  // in that playlist.
  Future<void> _open(YouTubeVideo video) =>
      YouTubePlayerScreen.open(context, [video], resume: _filter == YouTubeFilter.continueWatching);

  Future<void> _playWatchlist({int startIndex = 0}) =>
      YouTubePlayerScreen.open(context, _watchlist.items, startIndex: startIndex, fromWatchlist: true);

  /// The view / sort / filter switches (Windows).
  static bool get _smallPills => Platform.isAndroid;

  ButtonStyle _segmentStyle(BuildContext context) {
    final mono = tokens(context);
    final retro = RetroColors.isActive(context);
    final accent = retro ? const Color(0xFFFF28C8) : playerActiveColor(context);
    // Fork: calmer switches that sit with the page: no fill and one quiet
    // outline (also between the segments); only the chosen segment gets a
    // soft accent tint and bright text.
    final selectedBg = accent.withValues(alpha: retro ? 0.42 : 0.36);
    final outline = mono.outline.withValues(alpha: 0.55);
    return ButtonStyle(
      backgroundColor: WidgetStateProperty.resolveWith((s) {
        if (s.contains(WidgetState.selected)) return selectedBg;
        if (s.contains(WidgetState.hovered) || s.contains(WidgetState.focused)) return accent.withValues(alpha: 0.08);
        return Colors.transparent;
      }),
      overlayColor: WidgetStatePropertyAll(accent.withValues(alpha: 0.08)),
      foregroundColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Colors.white : mono.textMuted,
      ),
      iconColor: WidgetStatePropertyAll(retro ? const Color(0xFFFF8BE3) : Colors.white),
      side: WidgetStatePropertyAll(BorderSide(color: outline)),
      textStyle: WidgetStateProperty.resolveWith(
        (s) => TextStyle(
          fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
          // Fork: smaller pills on Android, so all fit in one row.
          fontSize: _smallPills ? 12 : null,
        ),
      ),
      // Same height as the search field beside them.
      minimumSize: WidgetStatePropertyAll(Size(0, _smallPills ? 30 : 40)),
      maximumSize: WidgetStatePropertyAll(Size(double.infinity, _smallPills ? 30 : 40)),
      padding: _smallPills ? const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10)) : null,
      visualDensity: _smallPills ? VisualDensity.compact : VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Focus(
        focusNode: _bodyFocus,
        child: ListenableBuilder(
          listenable: Listenable.merge([
            _settings,
            _service,
            _watchlist,
            _accountWatchLater,
            _history,
            _hype,
            YouTubeTvAccount.instance,
            YouTubeChannels.instance,
            DeArrow.instance,
          ]),
          builder: (context, _) {
            if (!_settings.isLoaded || !YouTubeChannels.instance.isLoaded) {
              return const Center(child: CircularProgressIndicator());
            }
            // Fork: the code sign-in alone (Android) is enough to leave the prompt.
            if (!YouTubeService.isAvailable && !YouTubeTvAccount.instance.isSignedIn) {
              return _ConnectPrompt(
                onAddChannels: _openChannels,
                // Fork: straight to the sign-in with a code.
                onSignIn: () => unawaited(showYouTubeTvSignIn(context)),
                onGuide: _openGuide,
              );
            }
            // Fork: Back (remote, Android, mouse) from Watchlist, Watch later,
            // History or Hype returns to Subscriptions first.
            if (_view != _YtView.subscriptions) {
              return PopScope(
                canPop: false,
                onPopInvokedWithResult: (didPop, _) {
                  if (!didPop) _backToSubscriptions();
                },
                // The TV remote's Back arrives as a key, before the main screen
                // moves focus to the sidebar.
                child: Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: (_, event) => handleBackKeyAction(event, _backToSubscriptions),
                  child: switch (_view) {
                    _YtView.watchlist => _buildWatchlist(context),
                    _YtView.accountWatchLater => _buildAccountWatchLater(context),
                    _YtView.hype => _buildHype(context),
                    _ => _buildHistory(context),
                  },
                ),
              );
            }
            // Fork: system back (Android, mouse back button) leaves the search.
            return PopScope(
              canPop: _query == null,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop && _query != null) _clearSearch();
              },
              child: _buildFeed(context),
            );
          },
        ),
      ),
    );
  }

  /// Fork: the videos "Play all" picks from: the selected channel group (or
  /// every channel), with the feed's Shorts, length and word filters.
  List<YouTubeVideo> _playAllSource() {
    final group = _group == YouTubeChannelGroupsBar.latestPerChannel
        ? null
        : YouTubeChannelGroups.instance.byName(_group);
    final all = _service.visibleVideos(sort: YouTubeSort.newest);
    return group == null
        ? all
        : [
            for (final v in all)
              if (group.channelIds.contains(v.channelId)) v,
          ];
  }

  Widget _buildFeed(BuildContext context) {
    final theme = Theme.of(context);
    final compact = MediaQuery.sizeOf(context).width < 1300;
    final mono = tokens(context);
    final searching = _query != null;
    final latestPerChannel = !searching && _group == YouTubeChannelGroupsBar.latestPerChannel;
    final group = searching || latestPerChannel ? null : YouTubeChannelGroups.instance.byName(_group);
    final sort = searching || latestPerChannel ? YouTubeSort.newest : _sort;
    final allVideos = _service.visibleVideos(sort: sort, filter: _filter);
    final List<YouTubeVideo> videos;
    if (searching) {
      videos = _results ?? const <YouTubeVideo>[];
    } else if (latestPerChannel) {
      // Fork: one card per channel, its newest upload, newest channels first.
      final seen = <String>{};
      videos = [
        for (final v in allVideos)
          if (seen.add(v.channelId.isEmpty ? v.channelTitle : v.channelId)) v,
      ];
    } else {
      videos = group == null ? allVideos : allVideos.where((v) => group.channelIds.contains(v.channelId)).toList();
    }
    final feedChannels = <String, String>{
      for (final v in _service.videos)
        if (v.channelId.isNotEmpty) v.channelId: v.channelTitle,
    };
    final error = _service.error;
    final updated = _service.lastUpdated;
    final subtitle = _sort == YouTubeSort.relevant ? YtStrings.relevantSubtitle : YtStrings.newestSubtitle;
    final banner = _settings.hiddenBannerDismissed
        ? null
        : !_settings.showShorts && !_settings.showPremieres
        ? YtStrings.hiddenBanner
        : !_settings.showShorts
        ? YtStrings.shortsHiddenBanner
        : !_settings.showPremieres
        ? YtStrings.premieresHiddenBanner
        : null;

    // Fork: with "Keep top bar visible" the header stays above the feed.
    final pinHeader = SettingsService.instance.read(SettingsService.pinTopBar);
    // Fork: title and icon buttons in one row, search on the left and the
    // view, sort and filter switches on the right below.
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (searching) ...[
                            IconButton(
                              tooltip: YtStrings.back,
                              onPressed: _clearSearch,
                              icon: const AppIcon.retro(Symbols.arrow_back_rounded),
                            ),
                            const SizedBox(width: 4),
                          ],
                          Flexible(
                            child: Text(
                              searching ? YtStrings.searchResults(_query!) : YtStrings.subscriptions,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        searching
                            ? YtStrings.searchSubtitle
                            : _service.isLoading && _service.channelCount > 0
                            ? YtStrings.loadingChannels(_service.channelsDone, _service.channelCount)
                            : updated == null
                            ? subtitle
                            : '$subtitle · ${YtStrings.updatedAgo(YtStrings.age(updated))}',
                        style: theme.textTheme.bodyMedium?.copyWith(color: mono.textMuted),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 4,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      // Fork: on Android search opens a dialog from here.
                      if (_smallPills)
                        IconButton(
                          tooltip: YtStrings.search,
                          onPressed: () => unawaited(_openSearchDialog()),
                          icon: const AppIcon.retro(Symbols.search_rounded),
                        ),
                      if (!searching) ...[
                        // Fork: minimum length, also in the settings.
                        if (!_smallPills)
                          PopupMenuButton<int>(
                            tooltip: _settings.minMinutes == 0
                                ? YtStrings.minLength
                                : '${YtStrings.minLength}: ${YtStrings.minLengthLabel(_settings.minMinutes)}',
                            initialValue: _settings.minMinutes,
                            onSelected: (m) => unawaited(_settings.setMinMinutes(m)),
                            itemBuilder: (_) => [
                              for (final m in YouTubeSettings.minMinutesChoices)
                                CheckedPopupMenuItem(
                                  value: m,
                                  checked: m == _settings.minMinutes,
                                  child: Text(YtStrings.minLengthLabel(m)),
                                ),
                            ],
                            icon: AppIcon.retro(
                              Symbols.timer_rounded,
                              retroOpacity: _settings.minMinutes == 0 ? 0.6 : null,
                            ),
                          ),
                        // Fork: play the selected group (or the whole feed).
                        YouTubePlayAllButton(videos: _playAllSource),
                      ],
                      IconButton(
                        tooltip: YtStrings.refresh,
                        onPressed: _service.isLoading
                            ? null
                            : () => unawaited(_service.refresh(reloadSubscriptions: true)),
                        icon: _service.isLoading
                            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                            : const AppIcon.retro(Symbols.refresh_rounded),
                      ),
                      // Fork: send watched videos to the YouTube history now.
                      if (_settings.syncHistory && !_smallPills)
                        IconButton(
                          tooltip: YtStrings.syncHistoryButton,
                          onPressed: _syncHistoryNow,
                          icon: const AppIcon.retro(Symbols.history_rounded),
                        ),
                      // Fork: history of new videos from favourite channels.
                      const YouTubeNotificationsButton(),
                      if (!_smallPills) ...[
                        IconButton(
                          tooltip: YtStrings.myPlaylists,
                          onPressed: () => unawaited(_showMyPlaylists()),
                          icon: const AppIcon.retro(Symbols.playlist_play_rounded),
                        ),
                        IconButton(
                          tooltip: YtStrings.addChannels,
                          onPressed: _openChannels,
                          icon: const AppIcon.retro(Symbols.add_to_queue_rounded),
                        ),
                        IconButton(
                          tooltip: YtStrings.guide,
                          onPressed: _openGuide,
                          icon: const AppIcon.retro(Symbols.help_rounded),
                        ),
                      ],
                      IconButton(
                        tooltip: YtStrings.settings,
                        onPressed: _openSettings,
                        icon: const AppIcon.retro(Symbols.settings_rounded),
                      ),
                      // Fork: Android keeps one row of icons; the rest is here.
                      if (_smallPills) _moreMenu(),
                    ],
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: _smallPills ? 8 : 12),
          // Fork: narrow screens (TV, Android, small windows): the view
          // switch gets its own line, search and the sort/filter pills the
          // next, so no label has to wrap.
          // Fork: narrow screens (Android, TV, small windows): one row with
          // the view switch, search and the sort / filter pills, scrolling
          // sideways when it doesn't fit.
          // Fork: Android (remote first): one row. The view switch, then
          // the sort and filter as single buttons that open a short list;
          // while searching, the query with a button to leave it.
          if (_smallPills)
            // Fork: Android (remote first): one compact row of chips: the
            // views, then the channel group, sort and filter, each opening a
            // short list; while searching, the query to change or leave.
            Theme(
              data: theme.copyWith(
                // Chips take their density from the theme (ChipThemeData has none).
                visualDensity: VisualDensity.compact,
                chipTheme: theme.chipTheme.copyWith(
                  labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                ),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  spacing: 8,
                  children: [
                    for (final view in _views)
                      ChoiceChip(
                        focusNode: _viewFocus[view],
                        label: Text(_viewLabel(view)),
                        selected: _view == view,
                        onSelected: (_) => _selectView(view),
                      ),
                    const SizedBox(height: 24, child: VerticalDivider(width: 16)),
                    if (searching)
                      InputChip(
                        avatar: const AppIcon(Symbols.search_rounded, size: 18),
                        label: Text(_query ?? ''),
                        onPressed: () => unawaited(_openSearchDialog()),
                        onDeleted: _clearSearch,
                      )
                    else ...[
                      YouTubeChannelGroupsBar(
                        compact: true,
                        selected: latestPerChannel ? YouTubeChannelGroupsBar.latestPerChannel : group?.name,
                        channels: feedChannels,
                        channelCategories: YouTubeCategories.ofChannels([
                          for (final v in _service.videos) (channelId: v.channelId, categoryId: v.categoryId),
                        ]),
                        onSelected: (name) => setState(() => _group = name),
                      ),
                      if (!latestPerChannel)
                        _choiceChip<YouTubeSort>(
                          icon: Symbols.sort_rounded,
                          value: _sort,
                          options: {YouTubeSort.newest: YtStrings.newest, YouTubeSort.relevant: YtStrings.mostRelevant},
                          onSelected: (v) => setState(() => _sort = v),
                        ),
                      _choiceChip<YouTubeFilter>(
                        icon: Symbols.filter_list_rounded,
                        value: _filter,
                        options: {
                          YouTubeFilter.all: YtStrings.all,
                          YouTubeFilter.unwatched: YtStrings.unwatched,
                          YouTubeFilter.continueWatching: YtStrings.continueWatching,
                        },
                        onSelected: (v) => setState(() => _filter = v),
                      ),
                    ],
                  ],
                ),
              ),
            )
          else if (compact) ...[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: 10,
                children: [
                  _viewSwitch(context),
                  _searchField(context),
                  if (!searching) ...[
                    if (!latestPerChannel)
                      SegmentedButton<YouTubeSort>(
                        style: _segmentStyle(context),
                        showSelectedIcon: false,
                        segments: [
                          ButtonSegment(value: YouTubeSort.newest, label: Text(YtStrings.newest)),
                          ButtonSegment(value: YouTubeSort.relevant, label: Text(YtStrings.mostRelevant)),
                        ],
                        selected: {_sort},
                        onSelectionChanged: (s) => setState(() => _sort = s.first),
                      ),
                    SegmentedButton<YouTubeFilter>(
                      style: _segmentStyle(context),
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(value: YouTubeFilter.all, label: Text(YtStrings.all)),
                        ButtonSegment(value: YouTubeFilter.unwatched, label: Text(YtStrings.unwatched)),
                        ButtonSegment(value: YouTubeFilter.continueWatching, label: Text(YtStrings.continueWatching)),
                      ],
                      selected: {_filter},
                      onSelectionChanged: (s) => setState(() => _filter = s.first),
                    ),
                  ],
                ],
              ),
            ),
          ] else
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _searchField(context),
                const SizedBox(width: 16),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 12,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _viewSwitch(context),
                        if (!searching) ...[
                          if (!latestPerChannel)
                            SegmentedButton<YouTubeSort>(
                              style: _segmentStyle(context),
                              showSelectedIcon: false,
                              segments: [
                                ButtonSegment(value: YouTubeSort.newest, label: Text(YtStrings.newest)),
                                ButtonSegment(value: YouTubeSort.relevant, label: Text(YtStrings.mostRelevant)),
                              ],
                              selected: {_sort},
                              onSelectionChanged: (s) => setState(() => _sort = s.first),
                            ),
                          SegmentedButton<YouTubeFilter>(
                            style: _segmentStyle(context),
                            showSelectedIcon: false,
                            segments: [
                              ButtonSegment(value: YouTubeFilter.all, label: Text(YtStrings.all)),
                              ButtonSegment(value: YouTubeFilter.unwatched, label: Text(YtStrings.unwatched)),
                              ButtonSegment(
                                value: YouTubeFilter.continueWatching,
                                label: Text(YtStrings.continueWatching),
                              ),
                            ],
                            selected: {_filter},
                            onSelectionChanged: (s) => setState(() => _filter = s.first),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
    final scroll = RefreshIndicator(
      onRefresh: () {
        if (_settings.showRecommended) unawaited(YouTubeRecommended.instance.refreshIfStale(force: true));
        return _service.refresh(reloadSubscriptions: true);
      },
      child: CustomScrollView(
        slivers: [
          // Fork: anything in the header (or the Continue card) selected with
          // the remote scrolls the page fully up, so the title isn't cut off.
          if (!pinHeader) SliverToBoxAdapter(child: _ScrollTopOnFocus(child: header)),
          // Fork: on Android the group is a chip in the header row.
          if (!searching && !_smallPills)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(32, 16, 32, 0),
              sliver: SliverToBoxAdapter(
                child: YouTubeChannelGroupsBar(
                  selected: latestPerChannel ? YouTubeChannelGroupsBar.latestPerChannel : group?.name,
                  channels: feedChannels,
                  channelCategories: YouTubeCategories.ofChannels([
                    for (final v in _service.videos) (channelId: v.channelId, categoryId: v.categoryId),
                  ]),
                  onSelected: (name) => setState(() => _group = name),
                ),
              ),
            ),
          if (_resumeVideo() case final resume? when !searching)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(32, _smallPills ? 8 : 16, 32, 0),
              sliver: SliverToBoxAdapter(
                child: _ScrollTopOnFocus(
                  child: _ResumeCard(video: resume.video, progress: resume.progress),
                ),
              ),
            ),
          if (_service.isLoading && !searching)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(32, 16, 32, 0),
              sliver: SliverToBoxAdapter(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: _service.progress,
                    minHeight: 3,
                    color: playerActiveColor(context),
                    backgroundColor: mono.outline,
                  ),
                ),
              ),
            ),
          if (!searching && banner != null)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(32, 20, 32, 0),
              sliver: SliverToBoxAdapter(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                    color: mono.surface,
                    borderRadius: BorderRadius.circular(mono.radiusMd),
                    border: Border.all(color: mono.outline),
                  ),
                  child: Row(
                    children: [
                      AppIcon(Symbols.filter_alt_rounded, size: 18, color: playerActiveColor(context)),
                      const SizedBox(width: 10),
                      Flexible(child: Text(banner)),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: () => _openSettings(YouTubeSettingsPage.feed),
                        child: Text(YtStrings.changeInSettings),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: YtStrings.dismiss,
                        visualDensity: VisualDensity.compact,
                        onPressed: () => unawaited(_settings.dismissHiddenBanner()),
                        icon: const AppIcon(Symbols.close_rounded, size: 18),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          // Fork: Google ended the login; say so and offer the sign-in.
          if (_settings.loginExpired && !_settings.isSignedIn)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(32, 20, 32, 0),
              sliver: SliverToBoxAdapter(
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: mono.surface,
                    borderRadius: BorderRadius.circular(mono.radiusMd),
                    border: Border.all(color: playerActiveColor(context).withValues(alpha: 0.7)),
                  ),
                  child: Row(
                    children: [
                      AppIcon(Symbols.lock_rounded, color: playerActiveColor(context)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(YtStrings.loginExpiredTitle, style: Theme.of(context).textTheme.titleSmall),
                            const SizedBox(height: 2),
                            Text(
                              YtStrings.loginExpiredText,
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: mono.textMuted),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      FilledButton(
                        onPressed: () => _openSettings(YouTubeSettingsPage.advanced),
                        child: Text(YtStrings.signInAgain),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (error != null && !searching && !(_settings.loginExpired && !_settings.isSignedIn))
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(32, 20, 32, 0),
              sliver: SliverToBoxAdapter(
                child: _ErrorCard(
                  error: error,
                  onRetry: error is YouTubeAuthException && error.signedOut
                      ? () => _openSettings(YouTubeSettingsPage.advanced)
                      : () => unawaited(_service.refresh()),
                ),
              ),
            ),
          // Fork: youtube.com's recommendations in a row, a line below it.
          if (!searching &&
              !latestPerChannel &&
              group == null &&
              _settings.showRecommended &&
              YouTubeRecommended.available)
            SliverPadding(
              // Fork: tighter on Android (TV).
              padding: EdgeInsets.fromLTRB(32, _smallPills ? 8 : 20, 32, 0),
              sliver: SliverToBoxAdapter(
                child: _RecommendedRow(
                  isWatched: _settings.isWatched,
                  progressOf: _settings.progressFraction,
                  inWatchlist: _watchlist.contains,
                  onOpen: (v) => unawaited(_open(v)),
                  onToggleWatchlist: (v) => unawaited(_watchlist.toggle(v)),
                  onMenu: (v, position) => unawaited(_showVideoMenu(v, position)),
                  onChannel: (v) => unawaited(_openChannel(v)),
                ),
              ),
            ),
          if (videos.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Text(
                  searching
                      ? (_results == null ? YtStrings.searching : YtStrings.noResults)
                      : _service.isLoading
                      ? YtStrings.loading
                      : group != null
                      ? YtStrings.emptyGroup
                      : YtStrings.empty,
                  style: theme.textTheme.bodyLarge?.copyWith(color: mono.textMuted),
                ),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(32, _smallPills ? 12 : 24, 32, 40),
              // Fork: each row as tall as its cards need (thumbnail plus
              // title lines), not a fixed ratio that left a gap under them.
              sliver: SliverLayoutBuilder(
                builder: (context, constraints) {
                  // Fork: smaller thumbnails on Android (TV).
                  final layout = _cardLayout(constraints.crossAxisExtent);
                  final spacing = layout.spacing;
                  final columns = layout.columns;
                  final cardWidth = layout.width;
                  final textScale = MediaQuery.textScalerOf(context).scale(1);
                  return SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      mainAxisSpacing: 16,
                      crossAxisSpacing: spacing,
                      mainAxisExtent: cardWidth * 9 / 16 + (sort == YouTubeSort.relevant ? 104 : 86) * textScale,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (context, i) => _VideoCard(
                        video: videos[i],
                        watched: _settings.isWatched(videos[i].id),
                        progress: _settings.progressFraction(videos[i].id),
                        reason: sort == YouTubeSort.relevant ? _service.relevanceReason(videos[i]) : null,
                        trendFactor: _service.trendFactor(videos[i]),
                        onTap: () => unawaited(_open(videos[i])),
                        inWatchlist: _watchlist.contains(videos[i].id),
                        onToggleWatchlist: () => unawaited(_watchlist.toggle(videos[i])),
                        onMenu: (position) => unawaited(_showVideoMenu(videos[i], position)),
                        onChannel: () => unawaited(_openChannel(videos[i])),
                      ),
                      childCount: videos.length,
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
    if (!pinHeader) return scroll;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      // A gap below the pinned header, so the feed doesn't scroll right
      // against the switches.
      children: [
        header,
        const SizedBox(height: 12),
        Expanded(child: scroll),
      ],
    );
  }

  /// Fork: the account's own playlists; one tap plays it.
  Future<void> _showMyPlaylists() async {
    final lists = await _service.myPlaylists().catchError(
      (Object _) => <({String id, String title, int count, String? thumbnail})>[],
    );
    if (!mounted) return;
    final picked = await showDialog<({String id, String title})>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(YtStrings.myPlaylists),
        children: [
          if (lists.isEmpty)
            Padding(padding: const EdgeInsets.all(24), child: Text(YtStrings.myPlaylistsEmpty))
          else
            for (final list in lists)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, (id: list.id, title: list.title)),
                child: Row(
                  children: [
                    const AppIcon.retro(Symbols.playlist_play_rounded, size: 20),
                    const SizedBox(width: 12),
                    Expanded(child: Text(list.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
                    Text('${list.count}'),
                  ],
                ),
              ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    await YouTubePlaylistScreen.open(context, playlistId: picked.id, title: picked.title);
  }

  Future<void> _syncHistoryNow() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (!YouTubeTvAccount.instance.isSignedIn) {
      messenger?.showSnackBar(SnackBar(content: Text(YtStrings.historySyncSignIn)));
      return;
    }
    // Reading the long history takes a moment.
    messenger?.showSnackBar(SnackBar(content: Text(YtStrings.importRunning)));
    final started = await YouTubeWebView.syncBothWays(now: true);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(content: Text(started > 0 ? YtStrings.historySyncStarted(started) : YtStrings.historySyncNowSub(0))),
    );
  }

  Future<void> _openChannel(YouTubeVideo video) async {
    var channelId = video.channelId;
    var channelTitle = video.channelTitle;
    // Fork: videos from the TV lists (Recommended) come without the
    // channel; the watch page names it.
    if (channelId.isEmpty) {
      final info = await YouTubeService.instance.watchPageInfo(video.id);
      channelId = info?.channelId ?? '';
      if (channelTitle.isEmpty) channelTitle = info?.channelTitle ?? '';
      if (!mounted) return;
      if (channelId.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(YtStrings.videoChannelUnknown)));
        return;
      }
    }
    await Navigator.of(
      context,
    ).push(ytRoute<void>('channel', (_) => YouTubeChannelScreen(channelId: channelId, channelTitle: channelTitle)));
  }

  Future<void> _showVideoMenu(YouTubeVideo video, Offset position) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final favorite = _settings.isFavorite(video.channelId);
    final progress = _settings.progressOf(video.id);
    final resumeAt = progress != null && progress.position >= 10 && progress.position / progress.duration < 0.95
        ? progress.position.floor()
        : null;
    final fraction = _settings.progressFraction(video.id);
    final unfinished = fraction != null && fraction > 0 && fraction < 0.95;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(position & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        PopupMenuItem(
          value: 'watchlist',
          child: Text(_watchlist.contains(video.id) ? YtStrings.removeFromWatchlist : YtStrings.addToWatchlist),
        ),
        // Fork: Watch later of the YouTube account.
        if (_hasAccountLists && !_accountWatchLater.contains(video.id))
          PopupMenuItem(value: 'accountWatchLater', child: Text(YtStrings.addToAccountWatchLater)),
        // Fork: into the open player's queue.
        if (YouTubePlayerScreen.isOpen && !YouTubePlayerScreen.isPlaying(video.id)) ...[
          PopupMenuItem(value: 'playNext', child: Text(YtStrings.playNext)),
          PopupMenuItem(value: 'playLater', child: Text(YtStrings.playLater)),
        ],
        PopupMenuItem(value: 'channel', child: Text(YtStrings.openChannel)),
        // Fork: saved for watching offline (Windows).
        if (YtDlpTool.isSupported && !video.isLive && !video.isUpcoming)
          PopupMenuItem(value: 'download', child: Text(YtStrings.downloadVideo)),
        PopupMenuItem(value: 'share', child: Text(YtStrings.copyLink)),
        if (resumeAt != null) PopupMenuItem(value: 'shareAt', child: Text(YtStrings.copyLinkAt(_clock(resumeAt)))),
        PopupMenuItem(
          value: 'favorite',
          child: Text(favorite ? YtStrings.unfavoriteChannel : YtStrings.favoriteChannelAction),
        ),
        const PopupMenuDivider(),
        // Fork: out of Continue watching (one, or all of them).
        if (unfinished) PopupMenuItem(value: 'removeContinue', child: Text(YtStrings.removeFromContinue)),
        if (_filter == YouTubeFilter.continueWatching)
          PopupMenuItem(value: 'clearContinue', child: Text(YtStrings.clearContinue)),
        PopupMenuItem(value: 'hide', child: Text(YtStrings.notInterested)),
        PopupMenuItem(value: 'mute', child: Text(YtStrings.muteChannel(video.channelTitle))),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'watchlist':
        await _watchlist.toggle(video);
      case 'accountWatchLater':
        await addToYouTubeWatchLater(context, video);
      case 'playNext' || 'playLater':
        if (YouTubePlayerScreen.enqueue(video, next: action == 'playNext')) {
          ScaffoldMessenger.maybeOf(
            context,
          )?.showSnackBar(SnackBar(content: Text(action == 'playNext' ? YtStrings.queuedNext : YtStrings.queuedLater)));
        }
      case 'channel':
        await _openChannel(video);
      case 'download':
        await downloadYouTubeVideo(context, video);
      case 'share' || 'shareAt':
        final url = Uri.https('youtu.be', '/${video.id}', {
          if (action == 'shareAt' && resumeAt != null) 't': '$resumeAt',
        });
        await Clipboard.setData(ClipboardData(text: url.toString()));
        if (mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(YtStrings.linkCopied)));
        }
      case 'favorite':
        await _settings.setFavorite(video.channelId, video.channelTitle, !favorite);
      case 'removeContinue':
        await _settings.removeProgress(video.id);
      case 'clearContinue':
        final ok = await showConfirmDialog(
          context,
          title: YtStrings.clearContinue,
          message: YtStrings.clearContinueMessage,
          confirmText: YtStrings.clearContinueConfirm,
          isDestructive: true,
        );
        if (ok) await _settings.clearUnfinishedProgress();
      case 'hide':
        await _settings.hideVideo(video.id);
      case 'mute':
        await _settings.setMuted(video.channelId, video.channelTitle, true);
    }
  }

  static String _clock(int seconds) {
    final h = seconds ~/ 3600;
    final m = (seconds ~/ 60) % 60;
    final sec = (seconds % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$sec' : '$m:$sec';
  }

  Widget _viewSwitch(BuildContext context) {
    return SegmentedButton<_YtView>(
      style: _segmentStyle(context),
      showSelectedIcon: false,
      segments: [
        ButtonSegment(value: _YtView.subscriptions, label: Text(YtStrings.subscriptions)),
        ButtonSegment(value: _YtView.watchlist, label: Text(YtStrings.watchlistCount(_watchlist.length))),
        // Fork: the YouTube account's own Watch later, kept apart.
        if (_hasAccountLists)
          ButtonSegment(
            value: _YtView.accountWatchLater,
            label: Text(YtStrings.accountWatchLaterCount(_accountWatchLater.length)),
          ),
        // Fork: the account's YouTube history.
        if (_hasAccountLists) ButtonSegment(value: _YtView.history, label: Text(YtStrings.history)),
        // Fork: the most hyped videos.
        if (_hasAccountLists) ButtonSegment(value: _YtView.hype, label: Text(YtStrings.hype)),
      ],
      selected: {_view},
      onSelectionChanged: (s) => _selectView(s.first),
    );
  }

  /// Fork: account lists come from the sign-in with a code.
  bool get _hasAccountLists => YouTubeTvAccount.instance.isSignedIn;

  Widget _buildWatchlist(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    final items = _watchlist.items;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
          sliver: SliverToBoxAdapter(
            child: Wrap(
              spacing: 16,
              runSpacing: 16,
              crossAxisAlignment: WrapCrossAlignment.end,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: YtStrings.back,
                      onPressed: _backToSubscriptions,
                      icon: const AppIcon(Symbols.arrow_back_rounded),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          YtStrings.watchlist,
                          style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          YtStrings.watchlistSubtitle,
                          style: theme.textTheme.bodyMedium?.copyWith(color: mono.textMuted),
                        ),
                      ],
                    ),
                  ],
                ),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _viewSwitch(context),
                    FilledButton.icon(
                      onPressed: items.isEmpty ? null : () => unawaited(_playWatchlist()),
                      icon: const AppIcon(Symbols.play_arrow_rounded, fill: 1),
                      label: Text(YtStrings.playAll),
                    ),
                    TextButton(
                      onPressed: items.isEmpty ? null : () => unawaited(_watchlist.clear()),
                      child: Text(YtStrings.clearWatchlist),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        // Fork: saved playlists, each opening the playlist.
        if (_watchlist.playlists.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(32, 24, 32, 0),
            sliver: SliverList.list(
              children: [
                Text(YtStrings.playlists, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                for (final p in _watchlist.playlists)
                  _SavedPlaylistRow(
                    title: p['title'] as String? ?? '',
                    thumbnail: p['thumb'] as String?,
                    count: (p['count'] as num?)?.toInt() ?? 0,
                    onTap: () => unawaited(
                      YouTubePlaylistScreen.open(
                        context,
                        playlistId: p['id'] as String,
                        title: p['title'] as String? ?? '',
                      ),
                    ),
                    onRemove: () => unawaited(_watchlist.removePlaylist(p['id'] as String)),
                  ),
                if (items.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Text(YtStrings.videos, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                ],
              ],
            ),
          ),
        if (items.isEmpty && _watchlist.playlists.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Text(YtStrings.watchlistEmpty, style: theme.textTheme.bodyLarge?.copyWith(color: mono.textMuted)),
            ),
          )
        else if (items.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(32, _watchlist.playlists.isEmpty ? 24 : 10, 32, 40),
            sliver: SliverReorderableList(
              itemCount: items.length,
              onReorderItem: (a, b) => unawaited(_watchlist.reorder(a, b)),
              itemBuilder: (context, i) => _WatchlistRow(
                key: ValueKey(items[i].id),
                index: i,
                video: items[i],
                onTap: () => unawaited(_playWatchlist(startIndex: i)),
                onRemove: () => unawaited(_watchlist.remove(items[i].id)),
              ),
            ),
          ),
      ],
    );
  }

  /// Fork: Watch later in its order, videos already watched left out
  /// (all of them when every one was watched).
  Future<void> _playAccountWatchLater() {
    final items = _accountWatchLater.items;
    final unwatched = [
      for (final v in items)
        if (!_settings.isWatched(v.id) && !v.isUpcoming) v,
    ];
    return YouTubePlayerScreen.open(context, unwatched.isEmpty ? items : unwatched);
  }

  Future<void> _refreshAccountWatchLater() async {
    final ok = await _accountWatchLater.refresh();
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(YtStrings.importFailed)));
    }
  }

  // Fork: the account's YouTube history view.
  Future<void> _refreshHistory() async {
    final ok = await _history.refresh();
    if (!ok && mounted && !_history.loading) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(YtStrings.importFailed)));
    }
  }

  Future<void> _refreshHype() async {
    final ok = await _hype.refresh();
    if (!ok && mounted && _hype.shelves.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(YtStrings.hypeEmpty)));
    }
  }

  /// Fork: YouTube's Hype leaderboard: the top 100, then the categories.
  Widget _buildHype(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    final shelves = _hype.shelves;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
          sliver: SliverToBoxAdapter(
            child: Wrap(
              spacing: 16,
              runSpacing: 16,
              crossAxisAlignment: WrapCrossAlignment.end,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: YtStrings.back,
                      onPressed: _backToSubscriptions,
                      icon: const AppIcon(Symbols.arrow_back_rounded),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            YtStrings.hype,
                            style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            YtStrings.hypeSubtitle,
                            style: theme.textTheme.bodyMedium?.copyWith(color: mono.textMuted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _viewSwitch(context),
                    IconButton(
                      tooltip: YtStrings.refresh,
                      onPressed: _hype.loading ? null : () => unawaited(_refreshHype()),
                      icon: _hype.loading
                          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : const AppIcon.retro(Symbols.refresh_rounded),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (shelves.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: _hype.loading
                  ? const CircularProgressIndicator()
                  : Text(YtStrings.hypeEmpty, style: theme.textTheme.bodyLarge?.copyWith(color: mono.textMuted)),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(32, _smallPills ? 12 : 24, 32, 40),
            sliver: SliverList.separated(
              itemCount: shelves.length,
              separatorBuilder: (context, index) => SizedBox(height: _smallPills ? 8 : 16),
              itemBuilder: (context, i) {
                final shelf = shelves[i];
                final title = YtStrings.hypeCategory(shelf.title);
                final playlistId = shelf.playlistId;
                return _HypeRow(
                  key: ValueKey('hype-${shelf.title}'),
                  title: title,
                  videos: shelf.videos,
                  onViewAll: playlistId == null
                      ? null
                      : () => unawaited(
                          YouTubePlaylistScreen.open(
                            context,
                            playlistId: playlistId,
                            title: '${YtStrings.hype}: $title',
                          ),
                        ),
                  cardBuilder: (v) => _VideoCard(
                    video: v,
                    watched: _settings.isWatched(v.id),
                    progress: _settings.progressFraction(v.id),
                    reason: null,
                    trendFactor: 0,
                    hypeRank: _hype.rankOf(v.id),
                    onTap: () => unawaited(_open(v)),
                    inWatchlist: _watchlist.contains(v.id),
                    onToggleWatchlist: () => unawaited(_watchlist.toggle(v)),
                    onMenu: (position) => unawaited(_showVideoMenu(v, position)),
                    onChannel: () => unawaited(_openChannel(v)),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildHistory(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    final items = _history.items;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
          sliver: SliverToBoxAdapter(
            child: Wrap(
              spacing: 16,
              runSpacing: 16,
              crossAxisAlignment: WrapCrossAlignment.end,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: YtStrings.back,
                      onPressed: _backToSubscriptions,
                      icon: const AppIcon(Symbols.arrow_back_rounded),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          YtStrings.history,
                          style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          YtStrings.historySubtitle,
                          style: theme.textTheme.bodyMedium?.copyWith(color: mono.textMuted),
                        ),
                      ],
                    ),
                  ],
                ),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _viewSwitch(context),
                    IconButton(
                      tooltip: YtStrings.refresh,
                      onPressed: _history.loading ? null : () => unawaited(_refreshHistory()),
                      icon: _history.loading
                          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : const AppIcon.retro(Symbols.refresh_rounded),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (items.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: _history.loading
                  ? const CircularProgressIndicator()
                  : Text(YtStrings.historyEmpty, style: theme.textTheme.bodyLarge?.copyWith(color: mono.textMuted)),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(32, 24, 32, 40),
            sliver: SliverList.builder(
              itemCount: items.length,
              itemBuilder: (context, i) {
                final video = items[i];
                // The app's own progress when it has one, else YouTube's bar.
                final own = _settings.progressOf(video.id);
                final double? progress = _settings.isWatched(video.id)
                    ? 1.0
                    : own != null && own.duration > 0
                    ? own.position / own.duration
                    : _history.progressOf(video.id);
                return _HistoryRow(
                  video: video,
                  progress: progress,
                  onTap: () => unawaited(YouTubePlayerScreen.open(context, _history.items, startIndex: i)),
                  onChannel: () => unawaited(_openChannel(video)),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildAccountWatchLater(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    final items = _accountWatchLater.items;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
          sliver: SliverToBoxAdapter(
            child: Wrap(
              spacing: 16,
              runSpacing: 16,
              crossAxisAlignment: WrapCrossAlignment.end,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: YtStrings.back,
                      onPressed: _backToSubscriptions,
                      icon: const AppIcon(Symbols.arrow_back_rounded),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          YtStrings.accountWatchLater,
                          style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          YtStrings.accountWatchLaterSubtitle,
                          style: theme.textTheme.bodyMedium?.copyWith(color: mono.textMuted),
                        ),
                      ],
                    ),
                  ],
                ),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _viewSwitch(context),
                    FilledButton.icon(
                      onPressed: items.isEmpty ? null : () => unawaited(_playAccountWatchLater()),
                      icon: const AppIcon(Symbols.play_arrow_rounded, fill: 1),
                      label: Text(YtStrings.playAll),
                    ),
                    // Fork: the other orders (newest, shuffle, …).
                    if (items.length > 1) YouTubePlayAllButton(videos: () => _accountWatchLater.items),
                    IconButton(
                      tooltip: YtStrings.refresh,
                      onPressed: _accountWatchLater.loading ? null : () => unawaited(_refreshAccountWatchLater()),
                      icon: _accountWatchLater.loading
                          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : const AppIcon.retro(Symbols.refresh_rounded),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (items.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Text(
                YtStrings.accountWatchLaterEmpty,
                style: theme.textTheme.bodyLarge?.copyWith(color: mono.textMuted),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(32, 24, 32, 40),
            sliver: SliverReorderableList(
              itemCount: items.length,
              onReorderItem: (_, _) {},
              itemBuilder: (context, i) => _WatchlistRow(
                key: ValueKey('yt-${items[i].id}'),
                index: i,
                video: items[i],
                onTap: () => unawaited(YouTubePlayerScreen.open(context, _accountWatchLater.items, startIndex: i)),
                onRemove: () => unawaited(removeFromYouTubeWatchLater(context, items[i])),
              ),
            ),
          ),
      ],
    );
  }
}

/// Fork: one video of the history: thumbnail with how far it was watched,
/// title and channel.
class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.video, required this.progress, required this.onTap, this.onChannel});

  final YouTubeVideo video;
  final double? progress;
  final VoidCallback onTap;
  final VoidCallback? onChannel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    final p = progress;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: mono.surface,
        borderRadius: BorderRadius.circular(mono.radiusMd),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(mono.radiusMd),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(mono.radiusSm),
                  child: SizedBox(
                    width: 160,
                    height: 90,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ColoredBox(color: RetroColors.isActive(context) ? RetroColors.dusk : mono.surface),
                        if (video.thumbnailUrl != null)
                          CachedNetworkImage(
                            imageUrl: video.thumbnailUrl!,
                            fit: BoxFit.cover,
                            memCacheWidth: 480,
                            errorBuilder: (_, _, _) => const SizedBox.shrink(),
                          ),
                        if (video.duration > Duration.zero)
                          Positioned(right: 6, bottom: 8, child: _Chip(text: YtStrings.duration(video.duration))),
                        if (p != null && p > 0)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: LinearProgressIndicator(
                              value: p.clamp(0.0, 1.0),
                              minHeight: 3,
                              backgroundColor: Colors.black45,
                              color: playerActiveColor(context),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Tooltip(
                        message: video.title.isEmpty ? video.id : video.title,
                        triggerMode: TooltipTriggerMode.manual,
                        waitDuration: const Duration(milliseconds: 400),
                        child: Text(
                          video.title.isEmpty ? video.id : video.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (video.channelTitle.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        InkWell(
                          onTap: onChannel,
                          child: Text(
                            video.channelTitle,
                            style: theme.textTheme.bodySmall?.copyWith(color: mono.textMuted),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Fork: youtube.com's recommendations for the signed-in player account, in
/// a sideways row above the subscriptions, with a line under it. Arrows page
/// through it with the mouse; the list refreshes at most hourly.
class _RecommendedRow extends StatefulWidget {
  const _RecommendedRow({
    required this.isWatched,
    required this.progressOf,
    required this.inWatchlist,
    required this.onOpen,
    required this.onToggleWatchlist,
    required this.onMenu,
    required this.onChannel,
  });

  final bool Function(String id) isWatched;
  final double? Function(String id) progressOf;
  final bool Function(String id) inWatchlist;
  final ValueChanged<YouTubeVideo> onOpen;
  final ValueChanged<YouTubeVideo> onToggleWatchlist;
  final void Function(YouTubeVideo video, Offset position) onMenu;
  final ValueChanged<YouTubeVideo> onChannel;

  @override
  State<_RecommendedRow> createState() => _RecommendedRowState();
}

class _RecommendedRowState extends State<_RecommendedRow> {
  // Fork: smaller cards on Android (TV), so more fit on the screen.
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    // Shows the kept list at once; reads a new one when it is over an hour old.
    unawaited(YouTubeRecommended.instance.refreshIfStale());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _page(int direction) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final target = (position.pixels + direction * position.viewportDimension * 0.9).clamp(
      0.0,
      position.maxScrollExtent,
    );
    unawaited(_scroll.animateTo(target, duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    final recommended = YouTubeRecommended.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([recommended, YouTubeSettings.instance, YouTubeService.instance]),
      builder: (context, _) {
        final videos = recommended.items;
        final textScale = MediaQuery.textScalerOf(context).scale(1);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(YtStrings.recommended, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(width: 8),
                if (recommended.loading)
                  const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                const Spacer(),
                IconButton(
                  tooltip: YtStrings.refresh,
                  visualDensity: VisualDensity.compact,
                  onPressed: recommended.loading ? null : () => unawaited(recommended.refreshIfStale(force: true)),
                  icon: const AppIcon(Symbols.refresh_rounded, size: 20),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: videos.isEmpty ? null : () => _page(-1),
                  icon: const AppIcon(Symbols.chevron_left_rounded, size: 22),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: videos.isEmpty ? null : () => _page(1),
                  icon: const AppIcon(Symbols.chevron_right_rounded, size: 22),
                ),
              ],
            ),
            SizedBox(height: Platform.isAndroid ? 2 : 8),
            if (videos.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  recommended.loading ? YtStrings.recommendedLoading : YtStrings.recommendedEmpty,
                  style: theme.textTheme.bodyMedium?.copyWith(color: mono.textMuted),
                ),
              )
            else
              // Fork: the same card size as the feed below.
              LayoutBuilder(
                builder: (context, constraints) {
                  final layout = _cardLayout(constraints.maxWidth);
                  return SizedBox(
                    height: layout.width * 9 / 16 + 86 * textScale,
                    child: ListView.separated(
                      controller: _scroll,
                      scrollDirection: Axis.horizontal,
                      itemCount: videos.length,
                      separatorBuilder: (context, index) => SizedBox(width: layout.spacing),
                      itemBuilder: (context, i) {
                        final v = videos[i];
                        return SizedBox(
                          width: layout.width,
                          child: _VideoCard(
                            video: v,
                            watched: widget.isWatched(v.id),
                            progress: widget.progressOf(v.id),
                            reason: null,
                            trendFactor: 0,
                            onTap: () => widget.onOpen(v),
                            inWatchlist: widget.inWatchlist(v.id),
                            onToggleWatchlist: () => widget.onToggleWatchlist(v),
                            onMenu: (position) => widget.onMenu(v, position),
                            onChannel: () => widget.onChannel(v),
                          ),
                        );
                      },
                    ),
                  );
                },
              ),
            SizedBox(height: Platform.isAndroid ? 4 : 12),
            Divider(height: 1, thickness: 1, color: frostedBarEdge(context)),
          ],
        );
      },
    );
  }
}

/// Fork: one row of the Hype leaderboard, scrolling sideways, with a button
/// for the whole list.
class _HypeRow extends StatefulWidget {
  const _HypeRow({
    super.key,
    required this.title,
    required this.videos,
    required this.cardBuilder,
    required this.onViewAll,
  });

  final String title;
  final List<YouTubeVideo> videos;
  final Widget Function(YouTubeVideo video) cardBuilder;
  final VoidCallback? onViewAll;

  @override
  State<_HypeRow> createState() => _HypeRowState();
}

class _HypeRowState extends State<_HypeRow> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _page(int direction) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final target = (position.pixels + direction * position.viewportDimension * 0.9).clamp(
      0.0,
      position.maxScrollExtent,
    );
    unawaited(_scroll.animateTo(target, duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic));
  }

  @override
  Widget build(BuildContext context) {
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                widget.title,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            if (widget.onViewAll != null) TextButton(onPressed: widget.onViewAll, child: Text(YtStrings.hypeViewAll)),
            // Touch and the remote scroll the row themselves.
            if (!Platform.isAndroid) ...[
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () => _page(-1),
                icon: const AppIcon(Symbols.chevron_left_rounded, size: 22),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () => _page(1),
                icon: const AppIcon(Symbols.chevron_right_rounded, size: 22),
              ),
            ],
          ],
        ),
        SizedBox(height: Platform.isAndroid ? 2 : 8),
        LayoutBuilder(
          builder: (context, constraints) {
            final layout = _cardLayout(constraints.maxWidth);
            return SizedBox(
              height: layout.width * 9 / 16 + 86 * textScale,
              child: ListView.separated(
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                itemCount: widget.videos.length,
                separatorBuilder: (context, index) => SizedBox(width: layout.spacing),
                itemBuilder: (context, i) =>
                    SizedBox(width: layout.width, child: widget.cardBuilder(widget.videos[i])),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// Fork: one card size for the feed grid and the Recommended row: as many
/// columns as fit at about the target width (smaller on Android / TV).
({double width, double spacing, int columns}) _cardLayout(double available) {
  final small = Platform.isAndroid;
  final spacing = small ? 12.0 : 24.0;
  final target = small ? 230.0 : 360.0;
  final columns = ((available + spacing) / (target + spacing)).ceil().clamp(1, 12);
  return (width: (available - spacing * (columns - 1)) / columns, spacing: spacing, columns: columns);
}

/// Fork: scrolls the enclosing list back to its top when something inside
/// [child] gets the focus.
class _ScrollTopOnFocus extends StatelessWidget {
  const _ScrollTopOnFocus({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (!focused) return;
        // After the default scroll into view, which would stop at the item.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final position = Scrollable.maybeOf(context)?.position;
          if (position == null || position.pixels <= 0) return;
          unawaited(position.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut));
        });
      },
      child: child,
    );
  }
}

class _VideoCard extends StatefulWidget {
  const _VideoCard({
    required this.video,
    required this.watched,
    required this.progress,
    required this.reason,
    required this.trendFactor,
    required this.onTap,
    required this.inWatchlist,
    required this.onToggleWatchlist,
    required this.onMenu,
    required this.onChannel,
    this.hypeRank,
  });

  /// Fork: place on the Hype leaderboard, shown on the picture.
  final int? hypeRank;
  final ValueChanged<Offset> onMenu;

  /// Fork: the channel name opens the channel page.
  final VoidCallback onChannel;
  final YouTubeVideo video;
  final bool watched;

  /// Fraction watched, from the saved resume position.
  final double? progress;
  final YouTubeRelevanceReason? reason;
  final double trendFactor;
  final VoidCallback onTap;
  final bool inWatchlist;
  final VoidCallback onToggleWatchlist;

  @override
  State<_VideoCard> createState() => _VideoCardState();
}

/// Fork: the time the feed was last left, read once per visit so the
/// markers don't vanish while the feed is open.
DateTime? _feedSeenAtOnOpen;

bool _isNewSinceLastVisit(YouTubeVideo video) {
  final seen = _feedSeenAtOnOpen;
  return seen != null && !video.isUpcoming && video.publishedKnown && video.publishedAt.isAfter(seen);
}

class _VideoCardState extends State<_VideoCard> {
  bool _highlighted = false;

  /// Fork: on a TV each card is one stop for the remote: OK plays, holding
  /// OK (or the menu key) opens the card's menu, which also holds the
  /// watchlist button's action. The buttons on the picture are left out.
  static final bool _tv = PlatformDetector.isTV();
  final _selectLongPress = DpadSelectLongPressController();

  @override
  void dispose() {
    _selectLongPress.dispose();
    super.dispose();
  }

  void _openMenuHere() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    widget.onMenu(box.localToGlobal(box.size.center(Offset.zero)));
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event.logicalKey == LogicalKeyboardKey.contextMenu) {
      if (event is KeyDownEvent) _openMenuHere();
      return KeyEventResult.handled;
    }
    return _selectLongPress.handleKeyEvent(
      event,
      isOwnerActive: () => mounted,
      onShortPress: widget.onTap,
      onLongPress: _openMenuHere,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    final accent = playerActiveColor(context);
    final gradient = PlayerStyle.of(context).progressGradient;
    final video = widget.video;
    final badge = video.isLive
        ? YtStrings.live
        : video.isUpcoming
        ? YtStrings.upcoming
        : (video.duration > Duration.zero ? YtStrings.duration(video.duration) : null);

    String? reasonText;
    Color? reasonColor;
    switch (widget.reason) {
      case YouTubeRelevanceReason.trending:
        reasonText = YtStrings.trending(widget.trendFactor.toStringAsFixed(widget.trendFactor >= 10 ? 0 : 1));
        reasonColor = gradient?.last ?? accent;
      case YouTubeRelevanceReason.favoriteChannel:
        reasonText = YtStrings.favoriteChannel;
        reasonColor = gradient?.first ?? accent;
      case null:
        break;
    }

    return Semantics(
      button: true,
      label: '${video.title}, ${video.channelTitle}',
      excludeSemantics: true,
      child: GestureDetector(
        onSecondaryTapUp: (d) => widget.onMenu(d.globalPosition),
        onLongPressStart: (d) => widget.onMenu(d.globalPosition),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _tv ? _onKey : null,
          child: InkWell(
            onTap: widget.onTap,
            onHover: (h) => setState(() => _highlighted = h),
            onFocusChange: (f) => setState(() => _highlighted = f),
            borderRadius: BorderRadius.circular(mono.radiusMd),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AspectRatio(
                    aspectRatio: 16 / 9,
                    child: AnimatedContainer(
                      duration: mono.fast,
                      decoration: BoxDecoration(
                        color: RetroColors.isActive(context) ? RetroColors.dusk : tokens(context).surface,
                        borderRadius: BorderRadius.circular(mono.radiusMd),
                        border: Border.all(color: _highlighted ? accent : mono.outline, width: _highlighted ? 2 : 1),
                        boxShadow: _highlighted
                            ? [BoxShadow(color: accent.withValues(alpha: 0.35), blurRadius: 16)]
                            : null,
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (DeArrow.instance.thumbnailFor(video) case final thumb?)
                            CachedNetworkImage(
                              imageUrl: thumb,
                              fit: BoxFit.cover,
                              memCacheWidth: 480,
                              errorBuilder: (_, _, _) => video.thumbnailUrl == null || video.thumbnailUrl == thumb
                                  ? const SizedBox.shrink()
                                  : CachedNetworkImage(
                                      imageUrl: video.thumbnailUrl!,
                                      memCacheWidth: 480,
                                      fit: BoxFit.cover,
                                    ),
                            ),
                          if (widget.hypeRank case final rank?)
                            Positioned(left: 8, bottom: 10, child: _Chip(text: '#$rank'))
                          else if (widget.watched)
                            Positioned(left: 8, bottom: 10, child: _Chip(text: YtStrings.watched))
                          // Fork: published since the feed was last looked at.
                          else if (_isNewSinceLastVisit(video))
                            Positioned(left: 8, bottom: 10, child: _Chip(text: YtStrings.newBadge)),
                          if (badge != null) Positioned(right: 8, bottom: 8, child: _Chip(text: badge)),
                          if (!_tv || widget.inWatchlist)
                            Positioned(
                              left: 6,
                              top: 6,
                              // On a TV only a mark that the video is on the watchlist.
                              child: IgnorePointer(
                                ignoring: _tv,
                                child: ExcludeFocus(
                                  excluding: _tv,
                                  child: _WatchlistButton(
                                    active: widget.inWatchlist,
                                    onPressed: widget.onToggleWatchlist,
                                  ),
                                ),
                              ),
                            ),
                          if (!_tv)
                            Positioned(
                              right: 6,
                              top: 6,
                              child: Builder(
                                builder: (buttonContext) => Tooltip(
                                  message: YtStrings.moreOptions,
                                  child: Material(
                                    color: Colors.black.withValues(alpha: 0.7),
                                    shape: CircleBorder(side: BorderSide(color: Colors.white.withValues(alpha: 0.35))),
                                    child: InkWell(
                                      customBorder: const CircleBorder(),
                                      onTap: () {
                                        final box = buttonContext.findRenderObject() as RenderBox;
                                        widget.onMenu(box.localToGlobal(box.size.bottomLeft(Offset.zero)));
                                      },
                                      child: const SizedBox(
                                        width: 34,
                                        height: 34,
                                        child: Center(
                                          child: AppIcon(Symbols.more_vert_rounded, size: 20, color: Colors.white),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (widget.watched || (widget.progress ?? 0) > 0)
                            Positioned(
                              left: 0,
                              bottom: 0,
                              height: 4,
                              right: 0,
                              child: FractionallySizedBox(
                                alignment: Alignment.centerLeft,
                                widthFactor: (widget.progress ?? 1.0).clamp(0.02, 1.0),
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: gradient != null && gradient.length >= 2
                                        ? LinearGradient(colors: gradient)
                                        : null,
                                    color: gradient == null || gradient.length < 2 ? accent : null,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  // Fork: the full title on hover.
                  Tooltip(
                    message: DeArrow.instance.titleFor(video),
                    triggerMode: TooltipTriggerMode.manual,
                    waitDuration: const Duration(milliseconds: 400),
                    child: Text(
                      DeArrow.instance.titleFor(video),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600, height: 1.3),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Flexible(
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: widget.onChannel,
                            child: Text(
                              '${YouTubeSettings.instance.isFavorite(video.channelId) ? '★ ' : ''}${video.channelTitle}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: mono.textMuted,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Text(
                        [
                          '',
                          if (video.publishedKnown) YtStrings.age(video.publishedAt),
                          if (video.viewCount > 0) YtStrings.views(video.viewCount),
                        ].join(' · '),
                        maxLines: 1,
                        style: theme.textTheme.bodySmall?.copyWith(color: mono.textMuted),
                      ),
                    ],
                  ),
                  if (reasonText != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      reasonText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(color: reasonColor, fontWeight: FontWeight.w600),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.75), borderRadius: BorderRadius.circular(5)),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: mono.surface,
        borderRadius: BorderRadius.circular(mono.radiusMd),
        border: Border.all(color: theme.colorScheme.error.withValues(alpha: 0.6)),
      ),
      child: Row(
        children: [
          AppIcon(Symbols.error_rounded, color: theme.colorScheme.error),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(YtStrings.errorTitle, style: theme.textTheme.titleSmall),
                const SizedBox(height: 2),
                Text(error.toString(), style: theme.textTheme.bodySmall?.copyWith(color: mono.textMuted)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          OutlinedButton(onPressed: onRetry, child: Text(YtStrings.retry)),
        ],
      ),
    );
  }
}

class _ConnectPrompt extends StatelessWidget {
  const _ConnectPrompt({required this.onAddChannels, required this.onSignIn, required this.onGuide});

  final VoidCallback onAddChannels;
  final VoidCallback onSignIn;
  final VoidCallback onGuide;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIcon(Symbols.smart_display_rounded, size: 56, color: playerActiveColor(context)),
              const SizedBox(height: 16),
              Text(YtStrings.connectTitle, style: theme.textTheme.headlineSmall),
              const SizedBox(height: 8),
              Text(
                YtStrings.connectBody,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: mono.textMuted),
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: onAddChannels,
                    icon: const AppIcon(Symbols.subscriptions_rounded, size: 18),
                    label: Text(YtStrings.addChannelsNoAccount),
                  ),
                  OutlinedButton.icon(
                    onPressed: onSignIn,
                    icon: const AppIcon(Symbols.account_circle_rounded, size: 18),
                    label: Text(YtStrings.tvSignIn),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextButton.icon(
                onPressed: onGuide,
                icon: const AppIcon(Symbols.help_rounded, size: 18),
                label: Text(YtStrings.guide),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WatchlistButton extends StatelessWidget {
  const _WatchlistButton({required this.active, required this.onPressed});

  final bool active;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final accent = playerActiveColor(context);
    return Tooltip(
      message: active ? YtStrings.removeFromWatchlist : YtStrings.addToWatchlist,
      child: Material(
        color: active ? Color.lerp(accent, Colors.black, 0.55) : Colors.black.withValues(alpha: 0.7),
        shape: CircleBorder(side: BorderSide(color: active ? accent : Colors.white.withValues(alpha: 0.35))),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: SizedBox(
            width: 34,
            height: 34,
            child: Center(
              child: AppIcon(active ? Symbols.check_rounded : Symbols.add_rounded, size: 20, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}

/// Fork: a playlist saved to the watchlist; opens the playlist.
class _SavedPlaylistRow extends StatelessWidget {
  const _SavedPlaylistRow({
    required this.title,
    required this.thumbnail,
    required this.count,
    required this.onTap,
    required this.onRemove,
  });

  final String title;
  final String? thumbnail;
  final int count;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    return _RemoveOnRight(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: mono.surface,
          borderRadius: BorderRadius.circular(mono.radiusMd),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(mono.radiusMd),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(mono.radiusSm),
                    child: SizedBox(
                      width: 160,
                      height: 90,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ColoredBox(color: RetroColors.isActive(context) ? RetroColors.dusk : mono.surface),
                          if (thumbnail != null)
                            CachedNetworkImage(
                              imageUrl: thumbnail!,
                              fit: BoxFit.cover,
                              memCacheWidth: 480,
                              errorBuilder: (_, _, _) => const SizedBox.shrink(),
                            ),
                          // The playlist mark: a dark band with the count.
                          Positioned(
                            right: 0,
                            top: 0,
                            bottom: 0,
                            width: 64,
                            child: ColoredBox(
                              color: Colors.black.withValues(alpha: 0.7),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  const AppIcon(Symbols.playlist_play_rounded, color: Colors.white, size: 22),
                                  if (count > 0)
                                    Text(
                                      '$count',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Tooltip(
                          message: title,
                          triggerMode: TooltipTriggerMode.manual,
                          waitDuration: const Duration(milliseconds: 400),
                          child: Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          [YtStrings.playlist, if (count > 0) YtStrings.videoCount(count)].join(' · '),
                          style: theme.textTheme.bodySmall?.copyWith(color: mono.textMuted),
                        ),
                      ],
                    ),
                  ),
                  _RemoveButton(tooltip: YtStrings.removeFromWatchlist, onPressed: onRemove),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WatchlistRow extends StatelessWidget {
  const _WatchlistRow({
    super.key,
    required this.index,
    required this.video,
    required this.onTap,
    required this.onRemove,
  });

  final int index;
  final YouTubeVideo video;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    return _RemoveOnRight(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: mono.surface,
          borderRadius: BorderRadius.circular(mono.radiusMd),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(mono.radiusMd),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  ReorderableDragStartListener(
                    index: index,
                    child: Tooltip(
                      message: YtStrings.dragToReorder,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: AppIcon(Symbols.drag_indicator_rounded, color: mono.textMuted),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 28,
                    child: Text(
                      '${index + 1}',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleSmall?.copyWith(color: mono.textMuted),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(mono.radiusSm),
                    child: SizedBox(
                      width: 160,
                      height: 90,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ColoredBox(color: RetroColors.isActive(context) ? RetroColors.dusk : tokens(context).surface),
                          if (video.thumbnailUrl != null)
                            CachedNetworkImage(
                              imageUrl: video.thumbnailUrl!,
                              fit: BoxFit.cover,
                              memCacheWidth: 480,
                              errorBuilder: (_, _, _) => const SizedBox.shrink(),
                            ),
                          if (video.duration > Duration.zero)
                            Positioned(right: 6, bottom: 6, child: _Chip(text: YtStrings.duration(video.duration))),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Tooltip(
                          message: video.title,
                          triggerMode: TooltipTriggerMode.manual,
                          waitDuration: const Duration(milliseconds: 400),
                          child: Text(
                            video.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          [
                            video.channelTitle,
                            if (video.publishedKnown) YtStrings.age(video.publishedAt),
                            if (video.viewCount > 0) YtStrings.views(video.viewCount),
                          ].join(' · '),
                          style: theme.textTheme.bodySmall?.copyWith(color: mono.textMuted),
                        ),
                      ],
                    ),
                  ),
                  _RemoveButton(tooltip: YtStrings.removeFromWatchlist, onPressed: onRemove),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One click back into the last unfinished video, where it stopped.
/// Fork: one stop for the remote (the card; OK resumes), clearly lit when
/// selected. The Resume button is for the mouse and touch.
class _ResumeCard extends StatefulWidget {
  const _ResumeCard({required this.video, required this.progress});

  final YouTubeVideo video;
  final ({double position, double duration}) progress;

  @override
  State<_ResumeCard> createState() => _ResumeCardState();
}

class _ResumeCardState extends State<_ResumeCard> {
  final _focus = FocusNode(debugLabel: 'youtube_resume_card');
  bool _focused = false;

  YouTubeVideo get video => widget.video;
  ({double position, double duration}) get progress => widget.progress;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  void _onFocus() {
    // Only the card itself, not its ✕.
    final focused = _focus.hasPrimaryFocus;
    if (focused != _focused) setState(() => _focused = focused);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _focus.dispose();
    super.dispose();
  }

  static String _clock(double seconds) {
    final d = Duration(seconds: seconds.round());
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(h > 0 ? 2 : 1, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    final style = PlayerStyle.of(context);
    final fraction = (progress.position / progress.duration).clamp(0.0, 1.0);
    final title = YouTubeSettings.instance.deArrowTitles ? DeArrow.instance.titleFor(video) : video.title;
    void resume() => unawaited(YouTubePlayerScreen.open(context, [video], resume: true));

    final accent = playerActiveColor(context);
    return _RemoveOnRight(
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(mono.radiusMd),
          boxShadow: _focused ? [BoxShadow(color: accent.withValues(alpha: 0.55), blurRadius: 16)] : null,
        ),
        child: Material(
          color: _focused ? Color.lerp(mono.surface, accent, 0.12) : mono.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(mono.radiusMd),
            side: _focused ? BorderSide(color: accent, width: 3) : BorderSide(color: accent.withValues(alpha: 0.6)),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            focusNode: _focus,
            onTap: resume,
            focusColor: Colors.transparent,
            child: Padding(
              // Fork: compact, one line of text less.
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: SizedBox(
                      width: 96,
                      height: 54,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (video.thumbnailUrl != null)
                            CachedNetworkImage(imageUrl: video.thumbnailUrl!, memCacheWidth: 480, fit: BoxFit.cover)
                          else
                            ColoredBox(color: mono.outline),
                          Align(
                            alignment: Alignment.bottomLeft,
                            child: FractionallySizedBox(
                              widthFactor: fraction,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors:
                                        style.progressGradient ??
                                        [playerActiveColor(context), playerActiveColor(context)],
                                  ),
                                ),
                                child: const SizedBox(height: 4, width: double.infinity),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Tooltip(
                          message: title,
                          triggerMode: TooltipTriggerMode.manual,
                          waitDuration: const Duration(milliseconds: 400),
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${YtStrings.resumeWatching} · ${video.channelTitle} · ${_clock(progress.position)} / ${_clock(progress.duration)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(color: mono.textMuted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  ExcludeFocus(
                    child: FilledButton.icon(
                      onPressed: resume,
                      style: _focused
                          ? FilledButton.styleFrom(side: const BorderSide(color: Colors.white, width: 2))
                          : null,
                      icon: const AppIcon(Symbols.play_arrow_rounded, fill: 1, size: 20),
                      label: Text(YtStrings.resumeAt(_clock(progress.position))),
                    ),
                  ),
                  _RemoveButton(
                    tooltip: YtStrings.dismiss,
                    onPressed: () => unawaited(YouTubeSettings.instance.dismissAllResumes()),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Fork: Right from an entry (or its last control) goes to its remove
/// button; Up and Down never land on it, so a remote can't select it by
/// accident.
class _RemoveOnRight extends StatelessWidget {
  const _RemoveOnRight({required this.child});

  final Widget child;

  static KeyEventResult _onKey(FocusNode row, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.arrowRight) return KeyEventResult.ignored;
    final current = FocusManager.instance.primaryFocus;
    if (current == null || _RemoveButton.nodes.contains(current)) return KeyEventResult.ignored;
    FocusNode? remove;
    for (final n in row.descendants) {
      if (_RemoveButton.nodes.contains(n) && n.canRequestFocus && n.context != null) {
        remove = n;
        break;
      }
    }
    if (remove == null) return KeyEventResult.ignored;
    final at = current.rect;
    // Another control further right in the entry goes first (Resume).
    final further = row.traversalDescendants.any(
      (n) =>
          n != current &&
          n.canRequestFocus &&
          n.context != null &&
          !current.ancestors.contains(n) &&
          n.rect.center.dx > at.center.dx + 1 &&
          n.rect.top < at.bottom &&
          n.rect.bottom > at.top,
    );
    if (further) return KeyEventResult.ignored;
    remove.requestFocus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) =>
      Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: _onKey, child: child);
}

/// Fork: the ✕ that removes an entry, clearly marked when selected.
class _RemoveButton extends StatefulWidget {
  const _RemoveButton({required this.tooltip, required this.onPressed});

  /// The buttons' focus nodes (a debug label is empty in release builds).
  static final Set<FocusNode> nodes = {};

  final String tooltip;
  final VoidCallback onPressed;

  @override
  State<_RemoveButton> createState() => _RemoveButtonState();
}

class _RemoveButtonState extends State<_RemoveButton> {
  final _focus = FocusNode(debugLabel: 'youtube_remove_entry', skipTraversal: true);
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _RemoveButton.nodes.add(_focus);
  }

  @override
  void dispose() {
    _RemoveButton.nodes.remove(_focus);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = playerActiveColor(context);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (f) => setState(() => _focused = f),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        margin: const EdgeInsets.only(left: 4),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: _focused ? accent : Colors.transparent,
          border: Border.all(color: _focused ? Colors.white : Colors.transparent, width: 2),
          boxShadow: _focused ? [BoxShadow(color: accent.withValues(alpha: 0.7), blurRadius: 14)] : null,
        ),
        child: IconButton(
          focusNode: _focus,
          tooltip: widget.tooltip,
          onPressed: widget.onPressed,
          style: IconButton.styleFrom(overlayColor: Colors.transparent),
          icon: AppIcon(Symbols.close_rounded, size: 20, color: _focused ? Colors.black : null),
        ),
      ),
    );
  }
}
