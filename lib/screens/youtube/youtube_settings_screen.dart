import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/youtube/youtube_auth.dart';
import '../../services/youtube/youtube_service.dart';
import '../../services/youtube/youtube_recommended.dart';
import '../../services/youtube/youtube_settings.dart';
import '../../services/youtube/youtube_account_history.dart';
import '../../services/youtube/youtube_tv_account.dart';
import '../../services/youtube/youtube_webview.dart';
import '../../services/youtube/youtube_account_watch_later.dart';
import '../../services/youtube/cast/youtube_cast.dart';
import '../../services/youtube/youtube_background_audio.dart';
import '../../theme/mono_tokens.dart';
import '../../theme/player_style.dart';
import '../../utils/app_logger.dart';
import '../../utils/platform_detector.dart';
import '../../widgets/app_icon.dart';
import 'youtube_channels_screen.dart';
import 'youtube_guide_screen.dart';
import 'youtube_strings.dart';
import 'youtube_tv_sign_in_dialog.dart';
import 'youtube_web_sign_in_screen.dart';
import 'youtube_routes.dart';

/// Fork: the YouTube settings' pages. The settings open on a short list of
/// them, each a page of its own, so the remote never has to scroll through
/// everything.
enum YouTubeSettingsPage {
  account,
  feed,
  player,
  channels,
  community,
  advanced,

  /// Fork: the player's button switches, opened from the Player page.
  playerButtons,

  /// Fork: Plezy as a cast screen for the YouTube apps.
  cast,
}

typedef _Page = YouTubeSettingsPage;

/// Sign-in and library options for the YouTube tab.
class YouTubeSettingsScreen extends StatefulWidget {
  const YouTubeSettingsScreen({super.key, this.page});

  /// The page to show; null for the list of pages.
  final YouTubeSettingsPage? page;

  /// Opens the settings, at [page] when given.
  static Future<void> open(BuildContext context, [YouTubeSettingsPage? page]) => Navigator.of(
    context,
  ).push(ytRoute<void>(page == null ? 'settings' : 'settings-${page.name}', (_) => YouTubeSettingsScreen(page: page)));

  @override
  State<YouTubeSettingsScreen> createState() => _YouTubeSettingsScreenState();
}

class _YouTubeSettingsScreenState extends State<YouTubeSettingsScreen> {
  final _settings = YouTubeSettings.instance;
  final _clientId = TextEditingController();
  final _clientSecret = TextEditingController();
  final _cacheLimit = TextEditingController();
  bool _busy = false;
  String? _message;
  int? _cacheBytes;
  bool _clearingCache = false;

  Future<void> _refreshCacheSize() async {
    if (!YouTubeWebView.isSupported) return;
    final size = await YouTubeWebView.cacheSize();
    if (mounted) setState(() => _cacheBytes = size);
  }

  Future<void> _saveCacheLimit() async {
    final value = int.tryParse(_cacheLimit.text.trim());
    if (value == null) {
      _cacheLimit.text = '${_settings.playerCacheLimitMb}';
      return;
    }
    await _settings.setPlayerCacheLimitMb(value);
    _cacheLimit.text = '${_settings.playerCacheLimitMb}';
  }

  Future<void> _clearCache() async {
    setState(() => _clearingCache = true);
    try {
      await YouTubeWebView.clearCache();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(YtStrings.cacheCleared)));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _clearingCache = false);
      await _refreshCacheSize();
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_refreshCacheSize());
    if (YouTubeWebView.isSupported && YouTubeWebView.playerSignedIn.value == null) {
      unawaited(YouTubeWebView.checkPlayerSignIn());
    }
    unawaited(
      _settings.load().then((_) {
        if (!mounted) return;
        _clientId.text = _settings.clientId;
        _clientSecret.text = _settings.clientSecret;
        _cacheLimit.text = '${_settings.playerCacheLimitMb}';
        setState(() {});
      }),
    );
  }

  @override
  void dispose() {
    _clientId.dispose();
    _clientSecret.dispose();
    _cacheLimit.dispose();
    super.dispose();
  }

  Future<void> _saveCredentials() async {
    await _settings.setClientId(_clientId.text);
    await _settings.setClientSecret(_clientSecret.text);
  }

  Future<void> _signIn() async {
    await _saveCredentials();
    if (!mounted) return;
    if (!_settings.hasCredentials) {
      setState(() => _message = YtStrings.needClientId);
      return;
    }
    setState(() {
      _busy = true;
      _message = YtStrings.signingIn;
    });
    try {
      await YouTubeAuth.instance.signIn();
      try {
        final account = await YouTubeService.instance.fetchAccount();
        if (account.name != null) await _settings.setAccountName(account.name!);
        if (account.channelId != null) await _settings.setAccountChannelId(account.channelId!);
      } catch (e) {
        appLogger.w('YouTube: could not read the channel name', error: e);
      }
      YouTubeService.instance.ensureStarted();
      if (mounted) setState(() => _message = null);
    } catch (e) {
      if (mounted) setState(() => _message = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    setState(() => _busy = true);
    await YouTubeAuth.instance.signOut();
    YouTubeService.instance.clear();
    if (mounted) setState(() => _busy = false);
  }

  bool _importing = false;

  void _say(String text) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));

  /// Fork: Watch later on youtube.com, shown as its own list in the feed.
  /// Fork: sends every watched video to the YouTube history again.
  Future<void> _resyncAllHistory() async {
    final n = _settings.watchedForHistoryCount;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(YtStrings.historyResyncAll),
        content: Text(YtStrings.historyResyncAllConfirm(n)),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: Text(YtStrings.cancel)),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(YtStrings.historyResyncStart),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _settings.resetHistorySynced();
    final started = await YouTubeWebView.backfillHistory(now: true);
    if (!mounted || started == 0) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(YtStrings.historySyncStarted(started))));
  }

  /// Fork: channels with the bell on "All" become favourites.
  Future<void> _importBells() async {
    if (_importing) return;
    _importing = true;
    _say(YtStrings.importRunning);
    try {
      final channels = await YouTubeWebView.bellChannels();
      if (!mounted) return;
      if (channels == null) {
        _say(YtStrings.importFailed);
        return;
      }
      var added = 0;
      for (final c in channels) {
        if (_settings.isFavorite(c.id)) continue;
        await _settings.setFavorite(c.id, c.title, true);
        added++;
      }
      if (mounted) _say(YtStrings.importBellsDone(added, channels.length));
    } finally {
      _importing = false;
    }
  }

  Future<void> _editTitleFilters() async {
    final controller = TextEditingController(text: _settings.titleFilters.join('\n'));
    final words = await showDialog<List<String>>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(YtStrings.titleFilters),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(YtStrings.titleFiltersHint),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                minLines: 5,
                maxLines: 10,
                decoration: const InputDecoration(border: OutlineInputBorder()),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.split('\n')),
            child: Text(MaterialLocalizations.of(context).saveButtonLabel),
          ),
        ],
      ),
    );
    controller.dispose();
    if (words != null) await _settings.setTitleFilters(words);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    final accent = playerActiveColor(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.page == null ? YtStrings.settings : _pageTitle(widget.page!)),
        actions: [
          const YouTubeHomeButton(),
          IconButton(
            tooltip: YtStrings.channels,
            onPressed: () =>
                Navigator.of(context).push(ytRoute<void>('channels', (_) => const YouTubeChannelsScreen())),
            icon: const AppIcon.retro(Symbols.subscriptions_rounded),
          ),
          IconButton(
            tooltip: YtStrings.guide,
            onPressed: () => Navigator.of(context).push(ytRoute<void>('guide', (_) => const YouTubeGuideScreen())),
            icon: const AppIcon.retro(Symbols.help_rounded),
          ),
        ],
      ),
      // Fork: a clearly visible focus on TV remotes (rows and buttons).
      body: Theme(
        data: _focusTheme(theme, accent),
        child: ListenableBuilder(
          listenable: _settings,
          builder: (context, _) {
            if (!_settings.isLoaded) return const Center(child: CircularProgressIndicator());
            final signedIn = _settings.isSignedIn;
            // Fork: show only what applies here. Without the in-app player
            // (Android for now) its settings are left out, and Google's
            // browser sign-in can't be finished on Android TV.
            final hasPlayer = YouTubeWebView.hasPlayer;
            final googleSignIn = !(Platform.isAndroid && PlatformDetector.isTV());
            final p = widget.page;
            if (p == null) return _buildHub(context, hasPlayer: hasPlayer, googleSignIn: googleSignIn);
            return ListView(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (p == _Page.account) ...[
                          // Fork: the sign-in with a code is the main account
                          // (subscriptions, lists, likes, history); the Google
                          // API sign-in below is only needed for comments.
                          _SectionTitle(YtStrings.tvSignIn),
                          _TvSignInCard(accent: accent, autofocus: !YouTubeWebView.isSupported),
                          const SizedBox(height: 24),
                          // Fork: the YouTube history, through the sign-in with a code.
                          ListenableBuilder(
                            listenable: YouTubeTvAccount.instance,
                            builder: (context, _) => !YouTubeTvAccount.instance.isSignedIn
                                ? const SizedBox.shrink()
                                : Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      _SectionTitle(YtStrings.history),
                                      _Card(
                                        children: [
                                          SwitchListTile(
                                            title: Text(YtStrings.historySync),
                                            subtitle: Text(YtStrings.historySyncSub),
                                            isThreeLine: true,
                                            value: _settings.syncHistory,
                                            onChanged: (v) async {
                                              await _settings.setSyncHistory(v);
                                              if (v) {
                                                unawaited(YouTubeWebView.backfillHistory());
                                                unawaited(YouTubeWebView.syncAccountProgress(now: true));
                                              }
                                            },
                                          ),
                                          if (_settings.syncHistory)
                                            FutureBuilder<List<(String, double)>>(
                                              future: _settings.historyBacklog(),
                                              builder: (context, snapshot) {
                                                final count = snapshot.data?.length ?? 0;
                                                return ListTile(
                                                  leading: AppIcon(Symbols.sync_rounded, color: mono.textMuted),
                                                  title: Text(YtStrings.historySyncNow),
                                                  subtitle: Text(YtStrings.historySyncNowSub(count)),
                                                  enabled: count > 0,
                                                  onTap: () async {
                                                    final started = await YouTubeWebView.backfillHistory(now: true);
                                                    if (!context.mounted || started == 0) return;
                                                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                                                      SnackBar(content: Text(YtStrings.historySyncStarted(started))),
                                                    );
                                                  },
                                                );
                                              },
                                            ),
                                          // Fork: a running sync, with how far it got.
                                          ValueListenableBuilder(
                                            valueListenable: YouTubeWebView.historySyncProgress,
                                            builder: (context, progress, _) {
                                              if (progress == null) return const SizedBox.shrink();
                                              final total = progress.total;
                                              final done = progress.done.clamp(0, total);
                                              return Padding(
                                                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                                                child: Column(
                                                  crossAxisAlignment: CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      YtStrings.historySyncProgress(done, total),
                                                      style: Theme.of(context).textTheme.bodyMedium,
                                                    ),
                                                    const SizedBox(height: 6),
                                                    ClipRRect(
                                                      borderRadius: BorderRadius.circular(3),
                                                      child: LinearProgressIndicator(
                                                        value: total == 0 ? null : done / total,
                                                        minHeight: 5,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              );
                                            },
                                          ),
                                          if (_settings.syncHistory)
                                            ListTile(
                                              leading: AppIcon(Symbols.restart_alt_rounded, color: mono.textMuted),
                                              title: Text(YtStrings.historyResyncAll),
                                              subtitle: Text(
                                                YtStrings.historyResyncAllSub(_settings.watchedForHistoryCount),
                                              ),
                                              enabled: _settings.watchedForHistoryCount > 0,
                                              onTap: () => unawaited(_resyncAllHistory()),
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 24),
                                    ],
                                  ),
                          ),
                        ],
                        if (p == _Page.advanced) ...[
                          if (googleSignIn) ...[
                            _SectionTitle(YtStrings.googleApiAccount),
                            _Card(
                              children: [
                                ListTile(
                                  leading: AppIcon(
                                    Symbols.account_circle_rounded,
                                    color: signedIn ? accent : mono.textMuted,
                                  ),
                                  title: Text(
                                    signedIn
                                        ? (_settings.accountName.isEmpty
                                              ? YtStrings.signedIn
                                              : YtStrings.signedInAs(_settings.accountName))
                                        : YtStrings.notSignedIn,
                                  ),
                                  subtitle: Text(YtStrings.readOnly),
                                  trailing: signedIn
                                      ? OutlinedButton(
                                          onPressed: _busy ? null : _signOut,
                                          child: Text(YtStrings.signOut),
                                        )
                                      : FilledButton(onPressed: _busy ? null : _signIn, child: Text(YtStrings.signIn)),
                                ),
                                if (signedIn && !_settings.canWrite)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                                    child: Text(
                                      YtStrings.writeAccessMissing,
                                      style: theme.textTheme.bodySmall?.copyWith(color: accent),
                                    ),
                                  ),
                                if (_settings.loginExpired && !signedIn)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                                    child: Text(
                                      YtStrings.loginExpiredText,
                                      style: theme.textTheme.bodySmall?.copyWith(color: accent),
                                    ),
                                  ),
                                if (_message != null)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                                    child: Text(
                                      _message!,
                                      style: theme.textTheme.bodySmall?.copyWith(color: mono.textMuted),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 24),
                            _SectionTitle(YtStrings.oauthClient),
                            _Card(
                              children: [
                                Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        YtStrings.oauthHelp,
                                        style: theme.textTheme.bodySmall?.copyWith(color: mono.textMuted, height: 1.45),
                                      ),
                                      const SizedBox(height: 8),
                                      TextButton.icon(
                                        onPressed: () => unawaited(
                                          launchUrl(
                                            Uri.parse('https://console.cloud.google.com/apis/credentials'),
                                            mode: LaunchMode.externalApplication,
                                          ),
                                        ),
                                        icon: const AppIcon(Symbols.open_in_new_rounded, size: 18),
                                        label: Text(YtStrings.openConsole),
                                      ),
                                      const SizedBox(height: 12),
                                      TextField(
                                        controller: _clientId,
                                        enabled: !signedIn,
                                        decoration: InputDecoration(labelText: YtStrings.clientId),
                                        onSubmitted: (_) => unawaited(_saveCredentials()),
                                      ),
                                      const SizedBox(height: 12),
                                      TextField(
                                        controller: _clientSecret,
                                        enabled: !signedIn,
                                        obscureText: true,
                                        decoration: InputDecoration(labelText: YtStrings.clientSecret),
                                        onSubmitted: (_) => unawaited(_saveCredentials()),
                                      ),
                                      if (!signedIn) ...[
                                        const SizedBox(height: 12),
                                        Align(
                                          alignment: Alignment.centerRight,
                                          child: OutlinedButton(
                                            onPressed: () => unawaited(_saveCredentials()),
                                            child: Text(YtStrings.save),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 24),
                          ],
                        ],
                        if (p == _Page.cast && YouTubeCast.isSupported) const _CastPage(),
                        if (p == _Page.feed) ...[
                          _SectionTitle(YtStrings.library),
                          _Card(
                            children: [
                              SwitchListTile(
                                title: Text(YtStrings.showShorts),
                                subtitle: Text(YtStrings.hiddenByDefault),
                                value: _settings.showShorts,
                                onChanged: (v) => unawaited(_settings.setShowShorts(v)),
                              ),
                              // Fork: the Recommended row needs an account sign-in.
                              if (YouTubeRecommended.available)
                                SwitchListTile(
                                  title: Text(YtStrings.showRecommended),
                                  subtitle: Text(YtStrings.showRecommendedSub),
                                  value: _settings.showRecommended,
                                  onChanged: (v) => unawaited(_settings.setShowRecommended(v)),
                                ),
                              if (YouTubeRecommended.available && _settings.showRecommended)
                                SwitchListTile(
                                  title: Text(YtStrings.recommendedSubscribedOnly),
                                  value: _settings.recommendedSubscribedOnly,
                                  onChanged: (v) => unawaited(_settings.setRecommendedSubscribedOnly(v)),
                                ),
                              SwitchListTile(
                                title: Text(YtStrings.showPremieres),
                                subtitle: Text(YtStrings.hiddenByDefault),
                                value: _settings.showPremieres,
                                onChanged: (v) => unawaited(_settings.setShowPremieres(v)),
                              ),
                              ListTile(
                                title: Text(YtStrings.minLength),
                                subtitle: Text(YtStrings.minLengthSub),
                                trailing: DropdownButton<int>(
                                  value: YouTubeSettings.minMinutesChoices.contains(_settings.minMinutes)
                                      ? _settings.minMinutes
                                      : 0,
                                  items: [
                                    for (final m in YouTubeSettings.minMinutesChoices)
                                      DropdownMenuItem(value: m, child: Text(YtStrings.minLengthLabel(m))),
                                  ],
                                  onChanged: (v) {
                                    if (v != null) unawaited(_settings.setMinMinutes(v));
                                  },
                                ),
                              ),
                              // Fork: hide feed videos by words in the title.
                              ListTile(
                                title: Text(YtStrings.titleFilters),
                                subtitle: Text(
                                  _settings.titleFilters.isEmpty
                                      ? YtStrings.titleFiltersHint
                                      : _settings.titleFilters.join(', '),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: const AppIcon(Symbols.edit_rounded, fill: 0),
                                onTap: () => unawaited(_editTitleFilters()),
                              ),
                              ListTile(
                                title: Text(YtStrings.refreshEvery),
                                trailing: DropdownButton<int>(
                                  value: _settings.refreshMinutes,
                                  underline: const SizedBox.shrink(),
                                  items: [
                                    for (final m in YouTubeSettings.refreshChoices)
                                      DropdownMenuItem(value: m, child: Text(YtStrings.minutes(m))),
                                  ],
                                  onChanged: (v) async {
                                    if (v == null) return;
                                    await _settings.setRefreshMinutes(v);
                                    YouTubeService.instance.ensureStarted();
                                  },
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (p == _Page.player) ...[
                          // Fork: the player's start speed, from the feed card.
                          _SectionTitle(YtStrings.playback),
                          _Card(
                            children: [
                              ListTile(
                                title: Text(YtStrings.defaultSpeed),
                                subtitle: Text(YtStrings.defaultSpeedSub),
                                trailing: DropdownButton<double>(
                                  value: YouTubeSettings.speedChoices.contains(_settings.playbackSpeed)
                                      ? _settings.playbackSpeed
                                      : 1.0,
                                  underline: const SizedBox.shrink(),
                                  items: [
                                    for (final s in YouTubeSettings.speedChoices)
                                      DropdownMenuItem(value: s, child: Text(YtStrings.speedLabel(s))),
                                  ],
                                  onChanged: (v) {
                                    if (v != null) unawaited(_settings.setPlaybackSpeed(v));
                                  },
                                ),
                              ),
                              // Fork: sound with the screen off (Android phones and tablets).
                              if (YouTubeBackgroundAudio.isSupported)
                                SwitchListTile(
                                  title: Text(YtStrings.backgroundPlay),
                                  subtitle: Text(YtStrings.backgroundPlaySub),
                                  isThreeLine: true,
                                  value: _settings.backgroundPlay,
                                  onChanged: (v) async {
                                    await _settings.setBackgroundPlay(v);
                                    YouTubeBackgroundAudio.instance.playerChanged();
                                  },
                                ),
                              // Fork: Auto quality waits while another window is in front (Windows).
                              if (YouTubeWebView.isSupported)
                                SwitchListTile(
                                  title: Text(YtStrings.raiseOnlyWhenActive),
                                  subtitle: Text(YtStrings.raiseOnlyWhenActiveSub),
                                  value: _settings.raiseQualityOnlyWhenActive,
                                  onChanged: (v) => unawaited(_settings.setRaiseQualityOnlyWhenActive(v)),
                                ),
                              // Fork: priority boost for the WebView2 player (Windows).
                              if (YouTubeWebView.isSupported)
                                SwitchListTile(
                                  title: Text(YtStrings.smoothWhileGaming),
                                  subtitle: Text(YtStrings.smoothWhileGamingSub),
                                  value: _settings.smoothWhileGaming,
                                  onChanged: (v) => unawaited(_settings.setSmoothWhileGaming(v)),
                                ),
                            ],
                          ),
                        ],
                        // Fork: one row on the Player page opens the switches.
                        if (p == _Page.player && hasPlayer) ...[
                          const SizedBox(height: 24),
                          _Card(
                            children: [
                              ListTile(
                                leading: AppIcon(Symbols.smart_button_rounded, color: accent),
                                title: Text(YtStrings.playerButtons),
                                subtitle: Text(
                                  YtStrings.playerButtonsCount(
                                    YouTubeSettings.playerButtons.where(_settings.showButton).length,
                                    YouTubeSettings.playerButtons.length,
                                  ),
                                ),
                                trailing: AppIcon(Symbols.chevron_right_rounded, color: mono.textMuted),
                                onTap: () =>
                                    unawaited(YouTubeSettingsScreen.open(context, YouTubeSettingsPage.playerButtons)),
                              ),
                            ],
                          ),
                        ],
                        if (p == _Page.playerButtons && hasPlayer) ...[
                          _Card(
                            children: [
                              // Fork: off means "in the ⋮ menu", not gone.
                              ListTile(
                                dense: true,
                                leading: AppIcon(Symbols.more_vert_rounded, color: mono.textMuted),
                                subtitle: Text(YtStrings.playerButtonsHint),
                              ),
                              SwitchListTile(
                                title: Text(YtStrings.showChannelStrip),
                                value: _settings.showChannelStrip,
                                onChanged: (v) => unawaited(_settings.setShowChannelStrip(v)),
                              ),
                              for (final id in YouTubeSettings.playerButtons)
                                SwitchListTile(
                                  dense: true,
                                  title: Text(YtStrings.buttonLabel(id)),
                                  value: _settings.showButton(id),
                                  onChanged: (v) => unawaited(_settings.setShowButton(id, v)),
                                ),
                            ],
                          ),
                        ],
                        if (p == _Page.community) ...[
                          const SizedBox(height: 24),
                          _SectionTitle(YtStrings.communityFeatures),
                          _Card(
                            children: [
                              SwitchListTile(
                                title: Text(YtStrings.deArrowTitles),
                                subtitle: Text(YtStrings.deArrowSub),
                                value: _settings.deArrowTitles,
                                onChanged: (v) => unawaited(_settings.setDeArrowTitles(v)),
                              ),
                              SwitchListTile(
                                title: Text(YtStrings.deArrowThumbs),
                                subtitle: Text(YtStrings.deArrowSub),
                                value: _settings.deArrowThumbnails,
                                onChanged: (v) => unawaited(_settings.setDeArrowThumbnails(v)),
                              ),
                              if (hasPlayer)
                                SwitchListTile(
                                  title: Text(YtStrings.returnDislikes),
                                  subtitle: Text(YtStrings.returnDislikesSub),
                                  value: _settings.returnDislikes,
                                  onChanged: (v) => unawaited(_settings.setReturnDislikes(v)),
                                ),
                            ],
                          ),
                        ],
                        if (p == _Page.channels) ...[
                          const SizedBox(height: 24),
                          _SectionTitle(YtStrings.hiddenAndMuted),
                          _Card(
                            children: [
                              SwitchListTile(
                                title: Text(YtStrings.notifyFavorites),
                                subtitle: Text(YtStrings.notifyFavoritesSub),
                                value: _settings.notifyFavorites,
                                onChanged: (v) => unawaited(_settings.setNotifyFavorites(v)),
                              ),
                              ListTile(
                                title: Text(YtStrings.favoriteChannels),
                                subtitle: _settings.favoriteChannels.isEmpty ? Text(YtStrings.noneYet) : null,
                              ),
                              for (final e in _settings.favoriteChannels.entries)
                                ListTile(
                                  dense: true,
                                  leading: AppIcon(Symbols.star_rounded, fill: 1, color: accent),
                                  title: Text(e.value),
                                  trailing: IconButton(
                                    tooltip: YtStrings.unfavoriteChannel,
                                    onPressed: () => unawaited(_settings.setFavorite(e.key, e.value, false)),
                                    icon: const AppIcon(Symbols.close_rounded),
                                  ),
                                ),
                              ListTile(
                                title: Text(YtStrings.mutedChannels),
                                subtitle: _settings.mutedChannels.isEmpty ? Text(YtStrings.noneYet) : null,
                              ),
                              for (final e in _settings.mutedChannels.entries)
                                ListTile(
                                  dense: true,
                                  leading: AppIcon(Symbols.visibility_off_rounded, color: mono.textMuted),
                                  title: Text(e.value),
                                  trailing: TextButton(
                                    onPressed: () => unawaited(_settings.setMuted(e.key, e.value, false)),
                                    child: Text(YtStrings.showHiddenAgain),
                                  ),
                                ),
                              if (hasPlayer) ...[
                                // Fork: comments hidden in the player's comment panel.
                                ListTile(
                                  title: Text(YtStrings.hiddenCommenters),
                                  subtitle: _settings.hiddenCommenters.isEmpty
                                      ? Text(YtStrings.hiddenCommentersNone)
                                      : null,
                                ),
                                for (final e in _settings.hiddenCommenters.entries)
                                  ListTile(
                                    dense: true,
                                    leading: AppIcon(Symbols.visibility_off_rounded, color: mono.textMuted),
                                    title: Text(e.value),
                                    trailing: TextButton(
                                      onPressed: () => unawaited(_settings.setCommenterHidden(e.key, e.value, false)),
                                      child: Text(YtStrings.showHiddenAgain),
                                    ),
                                  ),
                                ListTile(
                                  title: Text(YtStrings.hiddenComments(_settings.hiddenCommentCount)),
                                  trailing: _settings.hiddenCommentCount == 0
                                      ? null
                                      : TextButton(
                                          onPressed: () => unawaited(_settings.unhideAllComments()),
                                          child: Text(YtStrings.showHiddenAgain),
                                        ),
                                ),
                              ],
                              ListTile(
                                title: Text(YtStrings.hiddenVideos(_settings.hiddenVideoCount)),
                                trailing: _settings.hiddenVideoCount == 0
                                    ? null
                                    : TextButton(
                                        onPressed: () => unawaited(_settings.unhideAllVideos()),
                                        child: Text(YtStrings.showHiddenAgain),
                                      ),
                              ),
                            ],
                          ),
                        ],
                        if (p == _Page.player && hasPlayer) ...[
                          const SizedBox(height: 24),
                          _SectionTitle(YtStrings.captionsAndAudio),
                          _Card(
                            children: [
                              SwitchListTile(
                                title: Text(YtStrings.showCaptions),
                                subtitle: Text(YtStrings.showCaptionsSub),
                                value: _settings.captionsEnabled,
                                onChanged: (v) => unawaited(_settings.setCaptions(enabled: v)),
                              ),
                              ListTile(
                                title: Text(YtStrings.captionsLanguage),
                                trailing: DropdownButton<String>(
                                  value: _languageChoices.containsKey(_settings.captionsLanguage)
                                      ? _settings.captionsLanguage
                                      : 'en',
                                  underline: const SizedBox.shrink(),
                                  items: [
                                    for (final e in _languageChoices.entries)
                                      DropdownMenuItem(value: e.key, child: Text(e.value)),
                                  ],
                                  onChanged: (v) {
                                    if (v != null) unawaited(_settings.setCaptions(language: v));
                                  },
                                ),
                              ),
                              SwitchListTile(
                                title: Text(YtStrings.allowAutoCaptions),
                                subtitle: Text(YtStrings.allowAutoCaptionsSub),
                                value: _settings.captionsAllowAuto,
                                onChanged: (v) => unawaited(_settings.setCaptions(allowAuto: v)),
                              ),
                              SwitchListTile(
                                title: Text(YtStrings.translateCaptions),
                                subtitle: Text(YtStrings.translateCaptionsSub),
                                value: _settings.captionsTranslate,
                                onChanged: (v) => unawaited(_settings.setCaptions(translate: v)),
                              ),
                              ListTile(
                                title: Text(YtStrings.audioPreference),
                                subtitle: Text(YtStrings.audioPreferenceSub),
                                trailing: DropdownButton<String>(
                                  value:
                                      _settings.audioLanguage == 'original' ||
                                          _languageChoices.containsKey(_settings.audioLanguage)
                                      ? _settings.audioLanguage
                                      : 'original',
                                  underline: const SizedBox.shrink(),
                                  items: [
                                    DropdownMenuItem(value: 'original', child: Text(YtStrings.audioOriginal)),
                                    for (final e in _languageChoices.entries)
                                      DropdownMenuItem(value: e.key, child: Text(e.value)),
                                  ],
                                  onChanged: (v) {
                                    if (v != null) unawaited(_settings.setAudioLanguage(v));
                                  },
                                ),
                              ),
                            ],
                          ),
                        ],
                        // Fork: the player's own youtube.com sign-in (Windows):
                        // Premium and bell channels.
                        if (p == _Page.account && YouTubeWebView.isSupported) ...[
                          const SizedBox(height: 24),
                          _SectionTitle(YtStrings.playerAccount),
                          _Card(
                            children: [
                              ListTile(
                                leading: AppIcon(Symbols.workspace_premium_rounded, color: accent),
                                title: Text(YtStrings.playerAccount),
                                subtitle: Text(YtStrings.playerAccountSub),
                                // Fork: whether the player is signed in.
                                trailing: ValueListenableBuilder<bool?>(
                                  valueListenable: YouTubeWebView.playerSignedIn,
                                  builder: (context, signedIn, _) => Chip(
                                    avatar: AppIcon(
                                      signedIn == true
                                          ? Symbols.check_circle_rounded
                                          : signedIn == false
                                          ? Symbols.cancel_rounded
                                          : Symbols.hourglass_empty_rounded,
                                      size: 18,
                                    ),
                                    label: Text(
                                      signedIn == true
                                          ? YtStrings.playerSignedIn
                                          : signedIn == false
                                          ? YtStrings.playerSignedOut
                                          : YtStrings.playerChecking,
                                    ),
                                  ),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                                child: Wrap(
                                  spacing: 12,
                                  runSpacing: 8,
                                  children: [
                                    FilledButton(
                                      onPressed: () async {
                                        await Navigator.of(
                                          context,
                                        ).push(ytRoute<void>('signin', (_) => const YouTubeWebSignInScreen()));
                                        unawaited(YouTubeWebView.checkPlayerSignIn());
                                      },
                                      child: Text(YtStrings.signInPlayer),
                                    ),
                                    OutlinedButton(
                                      onPressed: () async {
                                        await YouTubeWebSignInScreen.signOut();
                                        YouTubeWebView.playerSignedIn.value = false;
                                      },
                                      child: Text(YtStrings.signOutPlayer),
                                    ),
                                  ],
                                ),
                              ),
                              // Fork: bells can only be read with the player's sign-in.
                              ListTile(
                                leading: AppIcon(Symbols.notifications_active_rounded, color: mono.textMuted),
                                title: Text(YtStrings.importBells),
                                subtitle: Text(YtStrings.importBellsSub),
                                onTap: () => unawaited(_importBells()),
                              ),
                            ],
                          ),
                        ],
                        // Fork: the player's browser cache (Windows).
                        if (p == _Page.advanced && YouTubeWebView.isSupported) ...[
                          const SizedBox(height: 24),
                          _SectionTitle(YtStrings.playerCacheSection),
                          _Card(
                            children: [
                              ListTile(
                                leading: AppIcon(Symbols.storage_rounded, color: mono.textMuted),
                                title: Text(YtStrings.cacheLimit),
                                subtitle: Text(YtStrings.cacheLimitSub),
                                trailing: SizedBox(
                                  width: 140,
                                  child: Focus(
                                    onFocusChange: (focused) {
                                      if (!focused) unawaited(_saveCacheLimit());
                                    },
                                    child: TextField(
                                      controller: _cacheLimit,
                                      keyboardType: TextInputType.number,
                                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                                      textAlign: TextAlign.end,
                                      decoration: const InputDecoration(isDense: true, suffixText: 'MB'),
                                      onSubmitted: (_) => unawaited(_saveCacheLimit()),
                                    ),
                                  ),
                                ),
                              ),
                              ListTile(
                                leading: AppIcon(Symbols.cleaning_services_rounded, color: mono.textMuted),
                                title: Text(YtStrings.playerCache),
                                subtitle: Text(YtStrings.playerCacheSub(YtStrings.fileSize(_cacheBytes ?? 0))),
                                trailing: OutlinedButton(
                                  onPressed: _clearingCache ? null : () => unawaited(_clearCache()),
                                  child: _clearingCache
                                      ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(strokeWidth: 2),
                                        )
                                      : Text(YtStrings.clearPlayerCache),
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (p == _Page.community && hasPlayer) ...[
                          const SizedBox(height: 24),
                          _SectionTitle(YtStrings.sponsorBlock),
                          _Card(
                            children: [
                              SwitchListTile(
                                title: Text(YtStrings.useSponsorBlock),
                                subtitle: Text(YtStrings.useSponsorBlockSub),
                                value: _settings.sponsorBlockEnabled,
                                onChanged: (v) => unawaited(_settings.setSponsorBlockEnabled(v)),
                              ),
                              for (final category in sponsorBlockDefaults.keys)
                                ListTile(
                                  enabled: _settings.sponsorBlockEnabled,
                                  title: Text(YtStrings.sbLabel(category)),
                                  subtitle: Text(YtStrings.sbDescription(category)),
                                  trailing: SegmentedButton<SegmentMode>(
                                    showSelectedIcon: false,
                                    style: _segmentStyle(context),
                                    segments: [
                                      ButtonSegment(value: SegmentMode.auto, label: Text(YtStrings.modeAuto)),
                                      ButtonSegment(value: SegmentMode.button, label: Text(YtStrings.modeButton)),
                                      ButtonSegment(value: SegmentMode.off, label: Text(YtStrings.modeOff)),
                                    ],
                                    selected: {_settings.segmentMode(category)},
                                    onSelectionChanged: _settings.sponsorBlockEnabled
                                        ? (s) => unawaited(_settings.setSegmentMode(category, s.first))
                                        : null,
                                  ),
                                ),
                              SwitchListTile(
                                title: Text(YtStrings.showSegments),
                                subtitle: Text(YtStrings.showSegmentsSub),
                                value: _settings.showSegmentsOnTimeline,
                                onChanged: _settings.sponsorBlockEnabled
                                    ? (v) => unawaited(_settings.setShowSegmentsOnTimeline(v))
                                    : null,
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                                child: Text(
                                  YtStrings.sbCredit,
                                  style: theme.textTheme.bodySmall?.copyWith(color: mono.textMuted),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

extension on _YouTubeSettingsScreenState {
  String _pageTitle(YouTubeSettingsPage page) => switch (page) {
    YouTubeSettingsPage.account => YtStrings.settingsAccount,
    YouTubeSettingsPage.feed => YtStrings.settingsFeed,
    YouTubeSettingsPage.player => YtStrings.settingsPlayer,
    YouTubeSettingsPage.channels => YtStrings.settingsChannels,
    YouTubeSettingsPage.community => YtStrings.settingsCommunity,
    YouTubeSettingsPage.advanced => YtStrings.settingsAdvanced,
    YouTubeSettingsPage.playerButtons => YtStrings.playerButtons,
    YouTubeSettingsPage.cast => YtStrings.settingsCast,
  };

  /// Fork: the settings' first page: one row per page, account first.
  Widget _buildHub(BuildContext context, {required bool hasPlayer, required bool googleSignIn}) {
    final mono = tokens(context);
    final accent = playerActiveColor(context);
    final tv = YouTubeTvAccount.instance;
    Widget row(YouTubeSettingsPage page, IconData icon, String subtitle, {bool autofocus = false}) => ListTile(
      autofocus: autofocus,
      leading: AppIcon(icon, color: accent),
      title: Text(_pageTitle(page)),
      subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: AppIcon(Symbols.chevron_right_rounded, color: mono.textMuted),
      onTap: () => unawaited(YouTubeSettingsScreen.open(context, page)),
    );

    return ListenableBuilder(
      listenable: tv,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: _Card(
                children: [
                  row(
                    YouTubeSettingsPage.account,
                    Symbols.account_circle_rounded,
                    tv.isSignedIn
                        ? YtStrings.tvSignedInAs(tv.accountName ?? YtStrings.tvSignedIn)
                        : YtStrings.settingsAccountSignedOut,
                    autofocus: true,
                  ),
                  row(YouTubeSettingsPage.feed, Symbols.dynamic_feed_rounded, YtStrings.settingsFeedSub),
                  if (hasPlayer)
                    row(YouTubeSettingsPage.player, Symbols.smart_display_rounded, YtStrings.settingsPlayerSub),
                  if (YouTubeCast.isSupported)
                    row(YouTubeSettingsPage.cast, Symbols.cast_rounded, YtStrings.settingsCastSub),
                  row(YouTubeSettingsPage.channels, Symbols.star_rounded, YtStrings.settingsChannelsSub),
                  row(
                    YouTubeSettingsPage.community,
                    Symbols.groups_rounded,
                    hasPlayer ? YtStrings.settingsCommunitySub : YtStrings.settingsCommunitySubNoPlayer,
                  ),
                  if (googleSignIn || YouTubeWebView.isSupported)
                    row(YouTubeSettingsPage.advanced, Symbols.tune_rounded, YtStrings.settingsAdvancedSub),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Fork: the TV-style sign-in: shows the code to enter at google.com/device
/// while it waits, then the account and a sign-out.
class _TvSignInCard extends StatefulWidget {
  const _TvSignInCard({required this.accent, this.autofocus = false});

  final Color accent;
  final bool autofocus;

  @override
  State<_TvSignInCard> createState() => _TvSignInCardState();
}

class _TvSignInCardState extends State<_TvSignInCard> {
  final _account = YouTubeTvAccount.instance;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_account.load());
  }

  @override
  void dispose() {
    _account.cancelSignIn();
    super.dispose();
  }

  bool _importing = false;

  Future<void> _importSubs() async {
    setState(() => _importing = true);
    final added = await _account.importSubscriptions();
    if (!mounted) return;
    setState(() => _importing = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(added == null ? YtStrings.tvImportSubsFailed : YtStrings.tvImportSubsDone(added))),
    );
  }

  Future<void> _signIn() async {
    setState(() => _error = null);
    final error = await _account.signIn();
    if (!mounted) return;
    setState(() => _error = error == 'Cancelled' ? null : error);
    if (error == null) {
      unawaited(YouTubeAccountWatchLater.instance.refresh());
      unawaited(YouTubeAccountHistory.instance.refresh());
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_account, _account.pending]),
      builder: (context, _) {
        final pending = _account.pending.value;
        return _Card(
          children: [
            ListTile(
              // Fork: the whole row starts the sign-in, so the remote reaches it.
              autofocus: widget.autofocus && !_account.isSignedIn,
              onTap: pending != null || _account.isSignedIn ? null : () => unawaited(_signIn()),
              leading: AppIcon(Symbols.tv_rounded, color: widget.accent),
              title: Text(YtStrings.tvSignIn),
              subtitle: Text(
                _account.isSignedIn
                    ? YtStrings.tvSignedInAs(_account.accountName ?? YtStrings.tvSignedIn)
                    : YtStrings.tvSignInSub,
              ),
            ),
            if (pending != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(YtStrings.tvSignInEnterAt(pending.url), style: theme.textTheme.bodyMedium),
                    YouTubeTvSignInLink(url: pending.url, code: pending.code),
                    const SizedBox(height: 8),
                    YouTubeTvSignInCode(code: pending.code, color: widget.accent),
                    const SizedBox(height: 4),
                    Text(YtStrings.tvSignInWaiting, style: theme.textTheme.bodySmall?.copyWith(color: mono.textMuted)),
                  ],
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ),

            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  if (pending != null)
                    OutlinedButton(onPressed: _account.cancelSignIn, child: Text(YtStrings.cancel))
                  else if (_account.isSignedIn) ...[
                    FilledButton(
                      onPressed: _importing ? null : () => unawaited(_importSubs()),
                      child: Text(YtStrings.tvImportSubs),
                    ),
                    OutlinedButton(onPressed: () => unawaited(_account.signOut()), child: Text(YtStrings.tvSignOut)),
                  ] else
                    FilledButton(onPressed: () => unawaited(_signIn()), child: Text(YtStrings.tvSignInButton)),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(
        text.toUpperCase(),
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          color: playerActiveColor(context),
          fontWeight: FontWeight.w700,
          letterSpacing: 1.4,
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final mono = tokens(context);
    // Fork: a Material, so the rows' focus and hover highlights draw on the
    // card instead of underneath its background.
    return Material(
      color: mono.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(mono.radiusLg),
        side: BorderSide(color: mono.outline),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );
  }
}

/// Fork: rows and buttons show a bold outline and tint when focused, so the
/// TV remote's position is easy to see.
ThemeData _focusTheme(ThemeData theme, Color accent) {
  final focusFill = accent.withValues(alpha: 0.28);
  WidgetStateProperty<BorderSide?> side(BorderSide? idle) => WidgetStateProperty.resolveWith(
    (s) => s.contains(WidgetState.focused) ? BorderSide(color: accent, width: 3) : idle,
  );
  final overlay = WidgetStateProperty.resolveWith<Color?>((s) => s.contains(WidgetState.focused) ? focusFill : null);
  return theme.copyWith(
    focusColor: focusFill,
    filledButtonTheme: FilledButtonThemeData(
      style: (theme.filledButtonTheme.style ?? const ButtonStyle()).copyWith(side: side(null), overlayColor: overlay),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: (theme.outlinedButtonTheme.style ?? const ButtonStyle()).copyWith(
        side: side(BorderSide(color: theme.colorScheme.outline)),
        overlayColor: overlay,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: (theme.textButtonTheme.style ?? const ButtonStyle()).copyWith(side: side(null), overlayColor: overlay),
    ),
  );
}

ButtonStyle _segmentStyle(BuildContext context) {
  final mono = tokens(context);
  final accent = playerActiveColor(context);
  final selectedBg = Color.lerp(accent, Colors.black, 0.55)!;
  final idleBg = Color.lerp(mono.surface, Colors.white, 0.07)!;
  return ButtonStyle(
    backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? selectedBg : idleBg),
    foregroundColor: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.selected) ? Colors.white : mono.textMuted,
    ),
    side: WidgetStateProperty.resolveWith(
      (s) => BorderSide(color: s.contains(WidgetState.selected) ? accent : mono.outline),
    ),
    visualDensity: VisualDensity.compact,
  );
}

const Map<String, String> _languageChoices = {
  'en': 'English',
  'de': 'Deutsch',
  'fr': 'Français',
  'es': 'Español',
  'it': 'Italiano',
  'nl': 'Nederlands',
  'pt': 'Português',
  'pl': 'Polski',
  'sv': 'Svenska',
  'da': 'Dansk',
  'nb': 'Norsk',
  'fi': 'Suomi',
  'tr': 'Türkçe',
  'ru': 'Русский',
  'uk': 'Українська',
  'ja': '日本語',
  'ko': '한국어',
  'zh': '中文',
  'hi': 'हिन्दी',
  'ar': 'العربية',
};

/// Fork: the cast screen's page: on/off, its name, how it is doing, the TV
/// code for phones elsewhere, and the phones connected now.
class _CastPage extends StatelessWidget {
  const _CastPage();

  @override
  Widget build(BuildContext context) {
    final cast = YouTubeCast.instance;
    final theme = Theme.of(context);
    final mono = tokens(context);
    return ListenableBuilder(
      listenable: cast,
      builder: (context, _) {
        final enabled = YouTubeSettings.instance.castEnabled;
        final status = cast.status;
        final statusText = cast.stoppedForBackground
            ? YtStrings.castStatusBackground
            : switch (status) {
                CastStatus.off => YtStrings.castStatusOff,
                CastStatus.connecting => YtStrings.castStatusConnecting,
                CastStatus.ready => cast.withAccount ? YtStrings.castStatusReadyAccount : YtStrings.castStatusReady,
                CastStatus.failed => YtStrings.castStatusFailed,
              };
        final notes = [
          if (status == CastStatus.ready && !cast.discoverable) YtStrings.castNotDiscoverable,
          if (Platform.isWindows) YtStrings.castFirewallHint,
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Card(
              children: [
                SwitchListTile(
                  autofocus: true,
                  title: Text(YtStrings.castEnable),
                  subtitle: Text(YtStrings.castEnableSub),
                  isThreeLine: true,
                  value: enabled,
                  onChanged: (v) => unawaited(cast.setEnabled(v)),
                ),
                if (enabled) ...[
                  ListTile(
                    title: Text(YtStrings.castName),
                    subtitle: Text(cast.screenName),
                    trailing: AppIcon(Symbols.edit_rounded, color: mono.textMuted),
                    onTap: () => unawaited(_rename(context)),
                  ),
                  ListTile(
                    title: Text(YtStrings.castStatus),
                    subtitle: Text([statusText, ...notes].join('\n')),
                    isThreeLine: notes.isNotEmpty,
                  ),
                ],
              ],
            ),
            if (enabled) ...[
              const SizedBox(height: 24),
              _SectionTitle(YtStrings.castDevices),
              _Card(
                children: [
                  if (cast.remotes.isEmpty)
                    ListTile(
                      leading: AppIcon(Symbols.smartphone_rounded, color: mono.textMuted),
                      title: Text(YtStrings.castNoDevices, style: TextStyle(color: mono.textMuted)),
                    ),
                  for (final remote in cast.remotes)
                    ListTile(
                      leading: AppIcon(Symbols.smartphone_rounded, color: playerActiveColor(context)),
                      title: Text(remote.name),
                      subtitle: remote.user == null || remote.user!.isEmpty ? null : Text(remote.user!),
                    ),
                  ListTile(
                    leading: AppIcon(Symbols.pin_rounded, color: playerActiveColor(context)),
                    title: Text(YtStrings.castLink),
                    subtitle: Text(YtStrings.castLinkSub),
                    enabled: status == CastStatus.ready,
                    onTap: () => unawaited(_showCode(context)),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              _Card(
                children: [
                  ListTile(
                    leading: AppIcon(Symbols.link_off_rounded, color: theme.colorScheme.error),
                    title: Text(YtStrings.castUnlinkAll),
                    subtitle: Text(YtStrings.castUnlinkAllSub),
                    onTap: () => unawaited(_unlinkAll(context)),
                  ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }

  Future<void> _rename(BuildContext context) async {
    final cast = YouTubeCast.instance;
    final controller = TextEditingController(text: cast.screenName);
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(YtStrings.castName),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 60,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(border: OutlineInputBorder()),
            onSubmitted: (v) => Navigator.of(dialogContext).pop(v),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(''), child: Text(YtStrings.castNameReset)),
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text(YtStrings.cancel)),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(controller.text), child: Text(YtStrings.save)),
        ],
      ),
    );
    controller.dispose();
    if (name == null) return;
    await cast.rename(name.trim());
  }

  Future<void> _unlinkAll(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(YtStrings.castUnlinkAll),
        content: Text(YtStrings.castUnlinkAllConfirm),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: Text(YtStrings.cancel)),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: Text(YtStrings.castUnlink)),
        ],
      ),
    );
    if (ok == true) await YouTubeCast.instance.unlinkAll();
  }

  Future<void> _showCode(BuildContext context) =>
      showDialog<void>(context: context, builder: (_) => const _CastCodeDialog());
}

/// Fork: the TV code to type into the YouTube app; renewed while open, and
/// closed by itself once a phone connects.
class _CastCodeDialog extends StatefulWidget {
  const _CastCodeDialog();

  @override
  State<_CastCodeDialog> createState() => _CastCodeDialogState();
}

class _CastCodeDialogState extends State<_CastCodeDialog> {
  final _cast = YouTubeCast.instance;
  String? _code;
  bool _loading = true;
  Timer? _renew;
  final Set<String> _remotesAtStart = {for (final r in YouTubeCast.instance.remotes) r.id};

  @override
  void initState() {
    super.initState();
    _cast.addListener(_onCast);
    unawaited(_load());
  }

  @override
  void dispose() {
    _renew?.cancel();
    _cast.removeListener(_onCast);
    super.dispose();
  }

  bool _closed = false;

  void _onCast() {
    // A phone that wasn't there before: linked, the code is done.
    if (_closed || !mounted || !_cast.remotes.any((r) => !_remotesAtStart.contains(r.id))) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final code = await _cast.pairingCode();
    if (!mounted) return;
    setState(() {
      _code = code;
      _loading = false;
    });
    _renew?.cancel();
    // Codes last about five minutes; a fresh one a little before.
    _renew = Timer(code == null ? const Duration(seconds: 15) : const Duration(minutes: 4), () => unawaited(_load()));
  }

  static String _format(String code) {
    final groups = <String>[];
    for (var i = 0; i < code.length; i += 3) {
      groups.add(code.substring(i, i + 3 > code.length ? code.length : i + 3));
    }
    return groups.join(' ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    final code = _code;
    return AlertDialog(
      title: Text(YtStrings.castLink),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(YtStrings.castLinkHelp),
            const SizedBox(height: 20),
            if (code != null)
              SelectableText(
                _format(code),
                textAlign: TextAlign.center,
                style: theme.textTheme.displaySmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: 2,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: playerActiveColor(context),
                ),
              )
            else
              Text(
                _loading ? YtStrings.castLinkWaiting : YtStrings.castLinkFailed,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
            const SizedBox(height: 16),
            Text(
              YtStrings.castLinkRenews,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: mono.textMuted),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(autofocus: true, onPressed: () => Navigator.of(context).pop(), child: Text(YtStrings.close)),
      ],
    );
  }
}
