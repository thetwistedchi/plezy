part of '../media_detail_screen.dart';

/// What the download action button shows for one download state.
class _DownloadButtonSpec {
  final Widget icon;
  final String? tooltip;
  final Color? foregroundColor;

  /// False while the download pipeline owns the item (queueing, queued,
  /// downloading): the button renders disabled.
  final bool interactive;

  const _DownloadButtonSpec({required this.icon, this.tooltip, this.foregroundColor, this.interactive = true});
}

/// Fork: a trailer search in flight. The YouTube search can take a few
/// seconds; a second press meanwhile would open a second player.
bool _trailerSearching = false;

extension _MediaDetailActionButtons on _MediaDetailScreenState {
  /// Fork: the languages in the series' files, for the series settings
  /// (null offline or without a client: the dialog then lists none).
  Future<({List<String> audio, List<String> subtitles})>? _seriesLanguages(BuildContext context, String seriesKey) {
    if (widget.isOffline) return null;
    final client = _getMediaClientForMetadata(context);
    final metadata = _metadata;
    final showId = switch (metadata.kind) {
      MediaKind.show => metadata.id,
      MediaKind.season => metadata.parentId,
      MediaKind.episode => metadata.grandparentId,
      _ => null,
    };
    if (client == null || showId == null) return null;
    return SeriesLanguages.of(client, seriesKey, showId);
  }

  Widget _buildActionButtons(MediaItem metadata) {
    // Tie asynchronous playback prompts to the actionable subtree, not the
    // route's State: a deleted first-route detail intentionally stays mounted.
    return Builder(builder: (context) => _buildAvailableActionButtons(context, metadata));
  }

  Future<void> _playYouTubeTrailer(BuildContext context, MediaItem metadata, MediaItem? serverTrailer) async {
    if (_trailerSearching) return;
    _trailerSearching = true;
    final year = metadata.year;
    final query = '${metadata.title ?? ''}${year != null ? ' $year' : ''} trailer';
    // Only the search is guarded: the player calls below can stay open (the
    // mini player) long after this press.
    final video = await YouTubeService.instance
        .searchFirstVideo(query, preferWord: 'trailer')
        .whenComplete(() => _trailerSearching = false);
    if (!context.mounted || !_canUseDetail) return;
    if (video != null) {
      if (YouTubeWebView.hasPlayer) {
        await YouTubePlayerScreen.open(context, [video]);
        return;
      }
      try {
        if (await launchUrl(video.watchUrl, mode: LaunchMode.externalApplication)) return;
      } catch (e) {
        appLogger.w('Could not open the YouTube app', error: e);
      }
      if (!context.mounted) return;
    }
    if (serverTrailer != null) {
      await navigateToVideoPlayer(context, metadata: serverTrailer, isLaunchCurrent: () => _canUseDetail);
      return;
    }
    showAppSnackBar(context, RetroStrings.noTrailer);
  }

  Widget _buildAvailableActionButtons(BuildContext context, MediaItem metadata) {
    final isTv = PlatformDetector.isTV();
    final tvScale = TvLayoutConstants.scaleOf(context);
    final actionSize = isTv ? _tvDetailActionSize * tvScale : 48.0;
    final playButtonLabel = _getPlayButtonLabel(metadata);
    final playIcon = _getPlayButtonIcon(metadata);
    final playActionLabel = playIcon == Symbols.resume_rounded ? t.common.resume : t.common.play;
    final playSemanticsLabel = playButtonLabel.isEmpty ? playActionLabel : '$playActionLabel $playButtonLabel';
    // Fork: a larger Play, always with its word.
    final playIconSize = isTv ? 28 * tvScale : 26.0;
    final playTextStyle = TextStyle(fontSize: isTv ? 21 * tvScale : 19, fontWeight: .w800);
    final playHeight = actionSize * 1.2;
    final playText = playButtonLabel.isNotEmpty ? '$playActionLabel $playButtonLabel' : playActionLabel;
    final playButtonIcon = AppIcon(playIcon, fill: 1, size: playIconSize);

    // Split "Play Version" segment (#1881): a visible second Play segment
    // that surfaces multiple versions without opening the ⋮ menu. Only when
    // the item itself carries a real choice — a movie/episode with more than
    // one inline version — and its server is reachable (offline playback and
    // unreachable servers have at most one playable version, so the picker
    // would offer versions that can't play; see #1440). Transcode-only
    // quality picking deliberately stays in the ⋮ menu: a chevron on every
    // item would stop signaling "multiple versions exist".
    final itemServerId = serverIdOrNull(metadata.serverId);
    final showVersionSplit =
        !widget.isOffline &&
        (metadata.isMovie || metadata.isEpisode) &&
        (metadata.mediaVersions?.length ?? 0) > 1 &&
        itemServerId != null &&
        context.read<MultiServerProvider>().serverManager.isClientOnline(itemServerId);
    // M3E split-button geometry: stadium outer corners, small joined inner
    // corners, a hairline gap between the two segments, and a trailing
    // segment narrower than a full action so it reads as Play's appendix.
    final splitGap = isTv ? 2.0 * tvScale : 2.0;
    final versionSegmentWidth = actionSize * 0.75;
    final splitInnerRadius = Radius.circular(isTv ? 8.0 * tvScale : 8.0);
    final splitOuterRadius = Radius.circular(actionSize / 2);
    // Resume shows a "from start" segment beside Play (desktop and TV).
    final restartTarget = playIcon == Symbols.resume_rounded
        ? (metadata.isShow ? _showPlayEpisode() : (metadata.isMovie || metadata.isEpisode ? metadata : null))
        : null;
    final showRestartSplit = restartTarget != null;
    final playShape = showVersionSplit || showRestartSplit
        ? RoundedRectangleBorder(
            borderRadius: BorderRadiusDirectional.horizontal(start: splitOuterRadius, end: splitInnerRadius),
          )
        : null;

    Future<void> onPlayPressed() async {
      if (!_canUseDetail) return;
      // For TV shows, play the episode the hero describes (focused on TV,
      // otherwise on-deck); with neither, the first episode of the first season.
      if (metadata.isShow) {
        final episode = _showPlayEpisode();
        if (episode != null) {
          appLogger.d('Playing episode: ${episode.title}');
          await navigateToVideoPlayerWithRefresh(
            context,
            metadata: episode,
            isOffline: widget.isOffline,
            onRefresh: _refreshWatchState,
            isLaunchCurrent: () => _canUseDetail,
            preferredAudioTrack: _pickedAudioTrack(metadata),
            preferredSubtitleTrack: _pickedSubtitleTrack(metadata),
          );
        } else {
          await _playFirstEpisode();
        }
      } else if (metadata.isSeason) {
        // For seasons, play the first episode
        if (_episodes.isNotEmpty) {
          await navigateToVideoPlayerWithRefresh(
            context,
            metadata: _episodes.first,
            isOffline: widget.isOffline,
            onRefresh: _refreshWatchState,
            isLaunchCurrent: () => _canUseDetail,
            preferredAudioTrack: _pickedAudioTrack(metadata),
            preferredSubtitleTrack: _pickedSubtitleTrack(metadata),
          );
        } else {
          await _playFirstEpisode();
        }
      } else {
        appLogger.d('Playing: ${metadata.title}');
        // For movies or episodes, play directly
        await navigateToVideoPlayerWithRefresh(
          context,
          metadata: metadata,
          isOffline: widget.isOffline,
          onRefresh: _refreshWatchState,
          isLaunchCurrent: () => _canUseDetail,
          preferredAudioTrack: _pickedAudioTrack(metadata),
          preferredSubtitleTrack: _pickedSubtitleTrack(metadata),
        );
      }
    }

    Future<void> onRestartPressed() async {
      final target = restartTarget;
      if (!_canUseDetail || target == null) return;
      final result = await navigateToVideoPlayer(
        context,
        metadata: target,
        isOffline: widget.isOffline,
        initialPosition: Duration.zero,
        isLaunchCurrent: () => _canUseDetail,
        preferredAudioTrack: _pickedAudioTrack(metadata),
        preferredSubtitleTrack: _pickedSubtitleTrack(metadata),
      );
      if (result == true && mounted) unawaited(_refreshWatchState());
    }

    Future<void> onPlayVersionPressed() async {
      if (!_canUseDetail) return;
      final didNavigate = await promptAndPlayVersion(context, metadata);
      // Same post-playback refresh plain Play gets from
      // navigateToVideoPlayerWithRefresh; the split segment is online-only.
      if (didNavigate && mounted) unawaited(_refreshWatchState());
    }

    final primaryTrailer = _getPrimaryTrailer();

    final isKeyboardMode = InputModeTracker.isKeyboardMode(context);
    final colorScheme = Theme.of(context).colorScheme;

    // In keyboard/d-pad mode, focused buttons get a prominent style.
    // overlayColor is set to transparent to prevent the Material focus
    // overlay from dimming the background color we set.
    final focusBg = colorScheme.inverseSurface;
    final focusFg = colorScheme.onInverseSurface;
    final tonalBg = colorScheme.secondaryContainer;
    final idleBg = isTv ? tonalBg.withValues(alpha: 0.38) : tonalBg;
    final tonalFg = colorScheme.onSecondaryContainer;
    final noOverlay = WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.focused)) return Colors.transparent;
      return null; // default for other states
    });

    ButtonStyle baseActionButtonStyle({
      Color? foregroundColor,
      EdgeInsetsGeometry? padding,
      bool showFocus = false,
      OutlinedBorder? shape,
    }) {
      if (!isKeyboardMode && !isTv) {
        if (padding != null) {
          return FilledButton.styleFrom(padding: padding, shape: shape);
        }
        return IconButton.styleFrom(
          minimumSize: const Size(48, 48),
          maximumSize: const Size(48, 48),
          foregroundColor: foregroundColor,
        );
      }

      return ButtonStyle(
        padding: padding != null ? WidgetStatePropertyAll(padding) : null,
        minimumSize: WidgetStatePropertyAll(padding == null ? Size.square(actionSize) : Size(0, actionSize)),
        maximumSize: padding == null ? WidgetStatePropertyAll(Size.square(actionSize)) : null,
        fixedSize: padding == null ? WidgetStatePropertyAll(Size.square(actionSize)) : null,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        overlayColor: noOverlay,
        backgroundColor: WidgetStatePropertyAll(showFocus ? focusBg : idleBg),
        foregroundColor: WidgetStatePropertyAll(showFocus ? focusFg : foregroundColor ?? tonalFg),
        shape: shape != null ? WidgetStatePropertyAll(shape) : null,
      );
    }

    // Fork: retrowave buttons are dark with a neon rim: magenta for Play
    // (with a glow off TV), violet for the round actions. Focus brightens the
    // rim instead of inverting the button, so the neon glyphs stay readable.
    final retro = RetroColors.isActive(context);
    ButtonStyle actionButtonStyle({
      Color? foregroundColor,
      EdgeInsetsGeometry? padding,
      bool showFocus = false,
      OutlinedBorder? shape,
    }) {
      final base = baseActionButtonStyle(
        foregroundColor: foregroundColor,
        padding: padding,
        showFocus: showFocus,
        shape: shape,
      );
      if (!retro) return base;
      final isPlay = padding != null;
      return base.copyWith(
        backgroundColor: const WidgetStatePropertyAll(RetroColors.night80),
        foregroundColor: WidgetStatePropertyAll(foregroundColor ?? retroTitleColor),
        side: WidgetStatePropertyAll(
          BorderSide(
            color: showFocus || isPlay ? const Color(0xFFFF2BD0) : RetroColors.violet,
            width: showFocus || isPlay ? 2 : 1,
          ),
        ),
        elevation: WidgetStatePropertyAll(isPlay && !isTv ? 6 : 0),
        shadowColor: const WidgetStatePropertyAll(Color(0xFFFF2BD0)),
      );
    }

    // Plays the resolved trailer. Shared by the row's trailer button and the
    // ⋮ menu item so the trailer stays reachable when the row hides its button.
    // Windows: trailers come from YouTube and play in the YouTube player
    // (mini player, queue); the server's own trailer is the fallback.
    // Android TV: the trailer opens in the device's YouTube app.
    final youTubeTrailers =
        (YouTubeWebView.isSupported || Platform.isAndroid) && !widget.isOffline && (metadata.isMovie || metadata.isShow);
    final VoidCallback? onPlayTrailer = youTubeTrailers
        ? () => unawaited(_playYouTubeTrailer(context, metadata, primaryTrailer))
        : primaryTrailer == null
        ? null
        : () =>
              unawaited(navigateToVideoPlayer(context, metadata: primaryTrailer, isLaunchCurrent: () => _canUseDetail));

    final gap = isTv ? 8.0 * tvScale : 12.0;

    Widget playButton(FocusableActionBuildState state) {
      return Semantics(
        label: playSemanticsLabel,
        button: true,
        onTap: onPlayPressed,
        excludeSemantics: true,
        child: SizedBox(
          height: playHeight,
          child: FilledButton(
            onPressed: onPlayPressed,
            style: actionButtonStyle(
              showFocus: state.showFocus,
              padding: .symmetric(horizontal: isTv ? 26 * tvScale : 24, vertical: isTv ? 9 * tvScale : 0),
              shape: playShape,
            ),
            child: Row(
              mainAxisSize: .min,
              children: [
                playButtonIcon,
                SizedBox(width: isTv ? 9 * tvScale : 10),
                Text(playText, style: playTextStyle),
              ],
            ),
          ),
        ),
      );
    }

    // The trailing segment of the split Play button. A plain FilledButton
    // (not IconButton) so both segments share color roles and focus styling.
    Widget versionButton(FocusableActionBuildState state) {
      return Semantics(
        label: t.mediaMenu.playVersion,
        button: true,
        onTap: onPlayVersionPressed,
        excludeSemantics: true,
        child: Tooltip(
          message: t.mediaMenu.playVersion,
          child: SizedBox(
            width: versionSegmentWidth,
            height: actionSize,
            child: FilledButton(
              onPressed: onPlayVersionPressed,
              style: actionButtonStyle(
                showFocus: state.showFocus,
                padding: .zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadiusDirectional.horizontal(start: splitInnerRadius, end: splitOuterRadius),
                ),
              ),
              child: AppIcon(Symbols.keyboard_arrow_down_rounded, fill: 1, size: playIconSize),
            ),
          ),
        ),
      );
    }

    // Middle or trailing segment: plays the resumable item from 0:00.
    Widget restartButton(FocusableActionBuildState state) {
      return Semantics(
        label: RetroStrings.playFromStart,
        button: true,
        onTap: onRestartPressed,
        excludeSemantics: true,
        child: Tooltip(
          message: RetroStrings.playFromStart,
          child: SizedBox(
            width: versionSegmentWidth,
            height: actionSize,
            child: FilledButton(
              onPressed: onRestartPressed,
              style: actionButtonStyle(
                showFocus: state.showFocus,
                padding: .zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadiusDirectional.horizontal(
                    start: splitInnerRadius,
                    end: showVersionSplit ? splitInnerRadius : splitOuterRadius,
                  ),
                ),
              ),
              child: AppIcon(Symbols.replay_rounded, fill: 1, size: playIconSize),
            ),
          ),
        ),
      );
    }

    Widget iconActionButton(
      FocusableActionBuildState state, {
      required Widget icon,
      required VoidCallback? onPressed,
      String? tooltip,
      Color? foregroundColor,
    }) {
      return IconButton.filledTonal(
        onPressed: onPressed,
        icon: icon,
        tooltip: tooltip,
        iconSize: isTv ? 21 * tvScale : 20,
        style: actionButtonStyle(foregroundColor: foregroundColor, showFocus: state.showFocus),
      );
    }

    final playAction = FocusableAction(
      debugLabel: 'detail_play',
      focusNode: _playButtonFocusNode,
      autofocus: isKeyboardMode,
      onPressed: onPlayPressed,
      builder: (context, state) => playButton(state),
    );

    final restartAction = showRestartSplit
        ? FocusableAction(
            debugLabel: 'detail_play_from_start',
            spacingBefore: splitGap,
            onPressed: onRestartPressed,
            builder: (context, state) => restartButton(state),
          )
        : null;

    final versionAction = showVersionSplit
        ? FocusableAction(
            debugLabel: 'detail_play_version',
            spacingBefore: splitGap,
            onPressed: onPlayVersionPressed,
            builder: (context, state) => versionButton(state),
          )
        : null;

    final trailerAction = onPlayTrailer == null
        ? null
        : FocusableAction(
            debugLabel: 'detail_trailer',
            onPressed: onPlayTrailer,
            builder: (context, state) => iconActionButton(
              state,
              onPressed: onPlayTrailer,
              icon: const AppIcon(Symbols.theaters_rounded, fill: 1),
              tooltip: t.tooltips.playTrailer,
            ),
          );

    // Fork, TV: audio and subtitle choices open as dialogs from the row (the
    // other layouts show the menus under it).
    final showTrackButtons = isTv && !widget.isOffline && (metadata.isMovie || metadata.isShow || metadata.isEpisode);
    final audioPickAction = showTrackButtons
        ? FocusableAction(
            debugLabel: 'detail_audio_track',
            onPressed: () => unawaited(_showAudioPickerDialog(context, metadata)),
            builder: (context, state) => iconActionButton(
              state,
              onPressed: () => unawaited(_showAudioPickerDialog(context, metadata)),
              icon: const AppIcon(Symbols.volume_up_rounded, fill: 1),
              tooltip: RetroStrings.audioTrack,
            ),
          )
        : null;
    final subtitlePickAction = showTrackButtons
        ? FocusableAction(
            debugLabel: 'detail_subtitle_track',
            onPressed: () => unawaited(_showSubtitlePickerDialog(context, metadata)),
            builder: (context, state) => iconActionButton(
              state,
              onPressed: () => unawaited(_showSubtitlePickerDialog(context, metadata)),
              icon: const AppIcon(Symbols.subtitles_rounded, fill: 1),
              tooltip: RetroStrings.subtitleTrack,
            ),
          )
        : null;

    // TV: the details page has no Ratings & links row, so the comparison of
    // all scores (and their median) opens from the action row.
    final titleLinks = _titleLinksFor(metadata);
    final scoresMedian = isTv ? ratingMedian([for (final link in titleLinks) ?link.rating]) : null;
    final scoresAction = scoresMedian == null
        ? null
        : FocusableAction(
            debugLabel: 'detail_scores',
            onPressed: () => unawaited(showRatingsBreakdown(context, titleLinks)),
            builder: (context, state) => iconActionButton(
              state,
              onPressed: () => unawaited(showRatingsBreakdown(context, titleLinks)),
              icon: const AppIcon(Symbols.star_rounded, fill: 1),
              tooltip: RetroStrings.allScores(scoresMedian.score),
            ),
          );

    final shuffleAction = (metadata.isShow || metadata.isSeason)
        ? FocusableAction(
            debugLabel: 'detail_shuffle',
            onPressed: () async {
              await _handleShufflePlayWithQueue(context, metadata);
            },
            builder: (context, state) => iconActionButton(
              state,
              onPressed: () async {
                await _handleShufflePlayWithQueue(context, metadata);
              },
              icon: const AppIcon(Symbols.shuffle_rounded, fill: 1),
              tooltip: t.tooltips.shufflePlay,
            ),
          )
        : null;

    final downloadAction = !widget.isOffline && !PlatformDetector.isAppleTV()
        ? FocusableAction(
            debugLabel: 'detail_download',
            onPressed: () => unawaited(_handleDownloadButtonPressed(context, metadata)),
            builder: (context, state) =>
                _buildDownloadButton(metadata, actionButtonStyle, tvScale, showFocus: state.showFocus),
          )
        : null;

    final watchedAction = FocusableAction(
      debugLabel: 'detail_watched',
      onPressed: () => unawaited(_handleWatchedTogglePressed(metadata)),
      builder: (context, state) =>
          _buildWatchedToggleButton(metadata, actionButtonStyle, tvScale, showFocus: state.showFocus),
    );

    // Watchlist toggle for the connected catalog sources (Trakt, MAL).
    // Membership reads each source's session snapshot — no per-open API
    // call. Filled when the item is on ANY source's watchlist; with several
    // candidates the press opens a source chooser.
    // Not in the compact tiers: on narrow screens it drops away first and
    // stays reachable through the ⋮ menu's watchlist entry.
    final watchlistStates = [
      for (final candidate in _watchlistCandidates) candidate.source.isOnWatchlist(metadata.kind, candidate.ids),
    ];
    final bool? onWatchlist = watchlistStates.contains(true)
        ? true
        : watchlistStates.contains(false)
        ? false
        : null;
    final watchlistAction = _watchlistCandidates.isEmpty
        ? null
        : FocusableAction(
            debugLabel: 'detail_watchlist',
            onPressed: () => unawaited(_handleWatchlistTogglePressed(metadata)),
            builder: (context, state) => KeyedSubtree(
              key: _watchlistButtonKey,
              child: iconActionButton(
                state,
                onPressed: onWatchlist == null ? null : () => unawaited(_handleWatchlistTogglePressed(metadata)),
                icon: AppIcon(
                  (onWatchlist ?? false) ? Symbols.bookmark_added_rounded : Symbols.bookmark_add_rounded,
                  fill: 1,
                ),
                tooltip: (onWatchlist ?? false) ? t.explore.removeFromWatchlist : t.explore.addToWatchlist,
              ),
            ),
          );

    // Fork: Plezy's own watchlist. Like the one above it drops away first on
    // narrow screens and stays reachable through the ⋮ menu.
    final onPlezyWatchlist = PlezyWatchlist.instance.contains(metadata);
    final plezyWatchlistAction = widget.isOffline || !PlezyWatchlist.supports(metadata)
        ? null
        : FocusableAction(
            debugLabel: 'detail_plezy_watchlist',
            onPressed: () => unawaited(_togglePlezyWatchlist(metadata)),
            builder: (context, state) => iconActionButton(
              state,
              onPressed: () => unawaited(_togglePlezyWatchlist(metadata)),
              icon: AppIcon(
                onPlezyWatchlist ? Symbols.playlist_add_check_rounded : Symbols.playlist_add_rounded,
                fill: 1,
              ),
              tooltip: onPlezyWatchlist ? RetroStrings.watchlistRemove : RetroStrings.watchlistAdd,
            ),
          );

    // Fork: Skip Intro / Skip Credits for this series, next to the ⋮ menu.
    // Not in the compact tiers; there the ⋮ menu entry stays the way in.
    final seriesSkipKey = widget.isOffline ? null : SeriesSkip.keyOf(metadata);
    Future<void> openSeriesSkip() async {
      if (seriesSkipKey == null) return;
      await showSeriesSkipDialog(
        context,
        seriesSkipKey,
        SeriesSkip.titleOf(metadata) ?? RetroStrings.seriesSkip,
        languages: _seriesLanguages(context, seriesSkipKey),
      );
      if (mounted) _setDetailState(() {});
    }

    final seriesSkipAction = seriesSkipKey == null
        ? null
        : FocusableAction(
            debugLabel: 'detail_series_skip',
            onPressed: () => unawaited(openSeriesSkip()),
            builder: (context, state) => iconActionButton(
              state,
              onPressed: () => unawaited(openSeriesSkip()),
              // Filled once the series has its own setting.
              icon: Builder(
                builder: (context) {
                  final own =
                      SeriesSkip.hasOverride(seriesSkipKey) || LibraryLanguageRules.forSeries(seriesSkipKey) != null;
                  return AppIcon(Symbols.video_settings_rounded, fill: own ? 1 : 0, retroFilled: own);
                },
              ),
              tooltip: RetroStrings.seriesSkip,
            ),
          );

    void showMoreActions() => _contextMenuKey.currentState?.showContextMenu(context);

    final moreActionsAction = widget.isOffline
        ? null
        : FocusableAction(
            debugLabel: 'detail_more',
            onPressed: showMoreActions,
            builder: (context, state) => _buildMoreActionsButton(
              metadata,
              actionButtonStyle,
              tvScale,
              onPlayTrailer: onPlayTrailer,
              showFocus: state.showFocus,
            ),
          );

    final allActions = <FocusableAction>[
      playAction,
      ?restartAction,
      ?versionAction,
      ?trailerAction,
      ?audioPickAction,
      ?subtitlePickAction,
      ?scoresAction,
      ?shuffleAction,
      ?downloadAction,
      watchedAction,
      ?watchlistAction,
      ?plezyWatchlistAction,
      ?seriesSkipAction,
      ?moreActionsAction,
    ];

    double playButtonWidthEstimate() {
      if (playButtonLabel.isEmpty) return 64.0;
      final textPainter = TextPainter(
        text: TextSpan(text: playButtonLabel, style: playTextStyle),
        maxLines: 1,
        textDirection: Directionality.of(context),
      )..layout();
      final textWidth = textPainter.width;
      textPainter.dispose();
      final horizontalPadding = isTv ? 34.0 * tvScale : 32.0;
      final iconGap = isTv ? 7.0 * tvScale : 8.0;
      return (horizontalPadding + playIconSize + iconGap + textWidth).clamp(64.0, double.infinity).toDouble();
    }

    final estimatedPlayWidth = playButtonWidthEstimate();
    double estimatedRowWidth(List<FocusableAction> actions) {
      if (actions.isEmpty) return 0;
      var width = estimatedPlayWidth;
      for (var i = 1; i < actions.length; i++) {
        final actionWidth = identical(actions[i], versionAction) || identical(actions[i], restartAction)
            ? versionSegmentWidth : actionSize;
        width += (actions[i].spacingBefore ?? gap) + actionWidth;
      }
      return width;
    }

    List<FocusableAction> compactActionsFor(double maxWidth) {
      if (widget.isOffline) {
        final compact = <FocusableAction>[playAction, watchedAction];
        if (maxWidth.isFinite && estimatedRowWidth(compact) > maxWidth) return [playAction];
        return compact;
      }

      final medium = <FocusableAction>[playAction, ?restartAction, ?versionAction, ?downloadAction, watchedAction, ?moreActionsAction];
      if (!maxWidth.isFinite || estimatedRowWidth(medium) <= maxWidth) return medium;

      final compact = <FocusableAction>[playAction, ?restartAction, ?versionAction, watchedAction, ?moreActionsAction];
      if (estimatedRowWidth(compact) <= maxWidth) return compact;

      return [playAction, ?restartAction, ?versionAction, ?moreActionsAction];
    }

    Widget actionBar(List<FocusableAction> actions) {
      final bar = FocusableActionBar(
        actions: actions,
        spacing: gap,
        onFocusChange: isTv ? _setTvDetailActionRowFocus : null,
        onNavigateUp: _focusAboveActionRow,
        onNavigateDown: _focusBelowActionRow,
      );
      return retro ? RetroIconScope(child: bar) : bar;
    }

    // Off TV the track status sits at the row's far end, right-aligned so it
    // reads as information about the row rather than a sixth button. It takes
    // only the leftover width and is the first thing to go, so the buttons
    // never compact because of it. On TV the hero is a 60% column, so the
    // status is placed at the screen edge by _buildTvDetailScreen instead.
    Widget? tracksStatusFor(List<FocusableAction> actions, double maxWidth) {
      if (isTv || !maxWidth.isFinite) return null;
      final remaining = maxWidth - estimatedRowWidth(actions) - gap;
      if (remaining < 160) return null;
      return _buildPlaybackTracksStatus(context, metadata, isTv: false, tvScale: tvScale, maxWidth: remaining);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        // TV screens are wide and D-pad focus should see every direct action.
        // On smaller online screens, hidden actions remain available from ⋮.
        // Fork: on TV the series skip button gives way first when the row
        // would reach past the hero column (the ⋮ menu still has it).
        final tvActions = isTv && maxWidth.isFinite && estimatedRowWidth(allActions) > maxWidth
            ? [for (final a in allActions) if (!identical(a, seriesSkipAction)) a]
            : allActions;
        // Off TV the Plezy watchlist button gives way before the row turns
        // compact.
        final withoutPlezyWatchlist = [for (final a in allActions) if (!identical(a, plezyWatchlistAction)) a];
        final actions = isTv || !maxWidth.isFinite || estimatedRowWidth(allActions) <= maxWidth
            ? tvActions
            : estimatedRowWidth(withoutPlezyWatchlist) <= maxWidth
            ? withoutPlezyWatchlist
            : compactActionsFor(maxWidth);
        final status = tracksStatusFor(actions, maxWidth);
        // Fork: on TV every action stays; when the hero column is too narrow
        // the row reaches past it instead of cutting off the last button.
        if (isTv && maxWidth.isFinite && estimatedRowWidth(actions) > maxWidth) {
          return OverflowBox(
            alignment: AlignmentDirectional.centerStart,
            minWidth: 0,
            maxWidth: estimatedRowWidth(actions) + gap,
            child: actionBar(actions),
          );
        }
        if (status == null) return actionBar(actions);
        return SizedBox(
          height: actionSize,
          child: Row(
            children: [
              actionBar(actions),
              Expanded(
                child: Align(alignment: .centerRight, child: status),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _togglePlezyWatchlist(MediaItem metadata) async {
    if (!_canUseDetail || _plezyWatchlistBusy) return;
    _plezyWatchlistBusy = true;
    try {
      await setOnPlezyWatchlist(context, metadata, listed: !PlezyWatchlist.instance.contains(metadata));
    } finally {
      _plezyWatchlistBusy = false;
    }
  }

  Future<void> _handleWatchlistTogglePressed(MediaItem metadata) async {
    if (!_canUseDetail) return;
    final candidates = _watchlistCandidates;
    if (candidates.isEmpty || _watchlistMutationInFlight) return;
    // Parity with the disabled pointer button: while every membership is
    // still unknown, a dpad press kicks the snapshot loads instead of
    // opening a chooser whose selection would silently no-op.
    if (candidates.every((c) => c.source.isOnWatchlist(metadata.kind, c.ids) == null)) {
      for (final candidate in candidates) {
        unawaited(candidate.source.ensureWatchlistLoaded());
      }
      return;
    }
    if (candidates.length == 1) {
      await _toggleWatchlistOn(metadata, candidates.single);
      return;
    }

    // Several providers can hold this item: choose per press. Each entry
    // shows that source's current membership.
    final renderBox = _watchlistButtonKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;
    final choice = await showWatchlistSourceChooser(
      context,
      kind: metadata.kind,
      candidates: candidates,
      anchorRect: renderBox.localToGlobal(Offset.zero) & renderBox.size,
      focusFirstItem: true,
    );
    if (choice == null || !_canUseDetail) return;
    await _toggleWatchlistOn(metadata, choice);
  }

  Future<void> _toggleWatchlistOn(MediaItem metadata, WatchlistCandidate candidate) async {
    if (!_canUseDetail) return;
    final current = candidate.source.isOnWatchlist(metadata.kind, candidate.ids);
    if (current == null || _watchlistMutationInFlight) return;
    _watchlistMutationInFlight = true;
    try {
      // Optimistic inside the source; the row/screens listening to
      // watchlistChanges (including this one) rebuild immediately.
      await mutateWatchlistMembership(metadata.kind, candidate, add: !current);
    } catch (_) {
      if (mounted) showErrorSnackBar(context, t.explore.watchlistUpdateFailed);
    } finally {
      _watchlistMutationInFlight = false;
    }
  }

  Future<void> _handleWatchedTogglePressed(MediaItem metadata) async {
    if (!_canUseDetail) return;
    try {
      final isWatched = metadata.isWatched;
      final outcome = await WatchActions.setWatched(context, metadata, watched: !isWatched, offline: widget.isOffline);
      if (!mounted || !_canUseDetail) return;
      switch (outcome) {
        case WatchMarkOutcome.queuedOffline:
          showAppSnackBar(context, isWatched ? t.messages.markedAsUnwatchedOffline : t.messages.markedAsWatchedOffline);
        case WatchMarkOutcome.marked:
          _watchStateChanged = true;
          showSuccessSnackBar(context, isWatched ? t.messages.markedAsUnwatched : t.messages.markedAsWatched);
        case WatchMarkOutcome.skipped:
          break;
      }
    } catch (e) {
      if (mounted) {
        showErrorSnackBar(context, t.messages.errorLoading(error: localizedErrorReason(e)));
      }
    }
  }

  Widget _buildWatchedToggleButton(
    MediaItem metadata,
    ButtonStyle Function({Color? foregroundColor, EdgeInsetsGeometry? padding, required bool showFocus})
    actionButtonStyle,
    double tvScale, {
    bool showFocus = false,
  }) {
    return IconButton.filledTonal(
      onPressed: () => unawaited(_handleWatchedTogglePressed(metadata)),
      icon: AppIcon(metadata.isWatched ? Symbols.remove_done_rounded : Symbols.check_rounded, fill: 1),
      tooltip: metadata.isWatched ? t.tooltips.markAsUnwatched : t.tooltips.markAsWatched,
      iconSize: PlatformDetector.isTV() ? 21 * tvScale : 20,
      style: actionButtonStyle(showFocus: showFocus),
    );
  }

  /// Fork: copy the title, and a link to the title on IMDb / TMDB.
  List<MediaMenuExtraEntry> _copyEntries(MediaItem metadata) {
    void copy(String text) {
      unawaited(Clipboard.setData(ClipboardData(text: text)));
      showAppSnackBar(context, RetroStrings.copied);
    }

    final title = metadata.title?.trim() ?? '';
    final year = metadata.year;
    final ids = _externalIds;
    final imdb = ids?.imdb;
    final tmdb = ids?.tmdb;
    final tmdbKind = metadata.isMovie ? 'movie' : metadata.isShow ? 'tv' : null;
    return [
      if (title.isNotEmpty)
        MediaMenuExtraEntry(
          icon: Symbols.content_copy_rounded,
          label: RetroStrings.copyTitle,
          onSelected: () => copy(year != null && (metadata.isMovie || metadata.isShow) ? '$title ($year)' : title),
        ),
      if (imdb != null && RegExp(r'^tt\d+$').hasMatch(imdb))
        MediaMenuExtraEntry(
          icon: Symbols.link_rounded,
          label: RetroStrings.copyImdbLink,
          onSelected: () => copy('https://www.imdb.com/title/$imdb/'),
        ),
      if (tmdb != null && tmdb > 0 && tmdbKind != null)
        MediaMenuExtraEntry(
          icon: Symbols.link_rounded,
          label: RetroStrings.copyTmdbLink,
          onSelected: () => copy('https://www.themoviedb.org/$tmdbKind/$tmdb'),
        ),
      // Fork: Skip Intro / Skip Credits for this series only.
      if (SeriesSkip.keyOf(metadata) case final seriesKey?)
        MediaMenuExtraEntry(
          icon: Symbols.video_settings_rounded,
          label: RetroStrings.seriesSkip,
          onSelected: () => unawaited(
            showSeriesSkipDialog(
              context,
              seriesKey,
              SeriesSkip.titleOf(metadata) ?? RetroStrings.seriesSkip,
              languages: _seriesLanguages(context, seriesKey),
            ),
          ),
        ),
    ];
  }

  Widget _buildMoreActionsButton(
    MediaItem metadata,
    ButtonStyle Function({Color? foregroundColor, EdgeInsetsGeometry? padding, required bool showFocus})
    actionButtonStyle,
    double tvScale, {
    VoidCallback? onPlayTrailer,
    bool showFocus = false,
  }) {
    return MediaContextMenu(
      key: _contextMenuKey,
      item: metadata,
      onRefresh: (source) => unawaited(_refreshItemInPlace(source)),
      onPlayTrailer: onPlayTrailer,
      extraEntries: _copyEntries(metadata),
      child: Builder(
        builder: (buttonContext) => IconButton.filledTonal(
          onPressed: () {
            if (!_canUseDetail) return;
            final renderBox = buttonContext.findRenderObject() as RenderBox?;
            if (renderBox != null) {
              final position = renderBox.localToGlobal(renderBox.size.center(Offset.zero));
              _contextMenuKey.currentState?.showContextMenu(buttonContext, position: position);
            }
          },
          icon: const AppIcon(Symbols.more_vert_rounded, fill: 1),
          iconSize: PlatformDetector.isTV() ? 21 * tvScale : 20,
          style: actionButtonStyle(showFocus: showFocus),
        ),
      ),
    );
  }

  /// Shared retry pipeline for failed/cancelled downloads: confirm download
  /// restrictions, re-resolve the version, then replace the existing download
  /// with a fresh queue entry.
  Future<void> _retryDownload(DownloadProvider downloadProvider, MediaItem metadata, String globalKey) async {
    if (!_canUseDetail) return;
    if (!await confirmBackgroundDownloadRestrictions(context) || !mounted || !_canUseDetail) return;

    final client = _getMediaClientForMetadata(context);
    if (client == null) return;

    final versionConfig = await _resolveDownloadVersion(context, metadata, client);
    if (versionConfig == null || !_canUseDetail) return;

    await downloadProvider.deleteDownload(globalKey);
    if (!_canUseDetail) return;
    try {
      await downloadProvider.queueDownload(metadata, client, versionConfig: versionConfig);
      if (mounted) showSuccessSnackBar(context, t.downloads.downloadQueued);
    } on CellularDownloadBlockedException {
      if (mounted) showErrorSnackBar(context, t.settings.cellularDownloadBlocked);
    }
  }

  Future<void> _handleDownloadButtonPressed(BuildContext context, MediaItem metadata) async {
    if (!_canUseDetail || !context.mounted) return;
    final downloadProvider = context.read<DownloadProvider>();
    final globalKey = metadata.globalKey;
    final ruleKey = _syncRuleKeyForMetadata(context, downloadProvider, metadata);
    final progress = downloadProvider.getProgress(globalKey);

    if (downloadProvider.isQueueing(globalKey) ||
        progress?.status == DownloadStatus.queued ||
        progress?.status == DownloadStatus.downloading) {
      return;
    }

    if (progress?.status == DownloadStatus.paused) {
      final client = _getMediaClientForMetadata(context);
      if (client == null) return;
      await downloadProvider.resumeDownload(globalKey, client);
      if (_canUseDetail && context.mounted) showAppSnackBar(context, t.downloads.downloadResumed);
      return;
    }

    if (progress?.status == DownloadStatus.failed) {
      // A failed download is the likeliest moment for the restriction to be
      // the actual cause, so check before spending another attempt on it.
      await _retryDownload(downloadProvider, metadata, globalKey);
      return;
    }

    if (progress?.status == DownloadStatus.cancelled) {
      final retry = await showConfirmDialog(
        context,
        title: t.downloads.cancelledDownloadTitle,
        message: t.downloads.cancelledDownloadMessage,
        cancelText: t.common.delete,
        confirmText: t.common.retry,
      );
      if (!_canUseDetail || !context.mounted) return;

      if (!retry) {
        await downloadProvider.deleteDownload(globalKey);
        if (_canUseDetail && context.mounted) showSuccessSnackBar(context, t.downloads.downloadDeleted);
      } else {
        await _retryDownload(downloadProvider, metadata, globalKey);
      }
      return;
    }

    if (progress?.status == DownloadStatus.partial) {
      if (downloadProvider.hasSyncRule(ruleKey)) {
        await _showSyncRuleActions(context, downloadProvider, metadata, ruleKey: ruleKey, downloadGlobalKey: globalKey);
        return;
      }
      if (!await confirmBackgroundDownloadRestrictions(context) || !_canUseDetail || !context.mounted) return;

      final client = _getMediaClientForMetadata(context);
      if (client == null) return;

      final versionConfig = await _resolveDownloadVersion(context, metadata, client);
      if (versionConfig == null || !_canUseDetail || !context.mounted) return;

      final count = await downloadProvider.queueMissingEpisodes(metadata, client, versionConfig: versionConfig);
      if (_canUseDetail && context.mounted) {
        final message = count > 0 ? t.downloads.episodesQueued(count: count) : t.downloads.allEpisodesAlreadyDownloaded;
        showAppSnackBar(context, message);
      }
      return;
    }

    if (downloadProvider.isDownloaded(globalKey)) {
      if (downloadProvider.hasSyncRule(ruleKey)) {
        await _showSyncRuleActions(context, downloadProvider, metadata, ruleKey: ruleKey, downloadGlobalKey: globalKey);
        return;
      }

      final canDownloadMore = metadata.isShow || metadata.isSeason;
      Future<void> confirmAndDelete() async {
        final confirmed = await showDeleteConfirmation(
          context,
          title: t.downloads.deleteDownload,
          message: t.downloads.deleteConfirm(title: metadata.displayTitle),
        );
        if (confirmed && _canUseDetail && context.mounted) {
          await downloadProvider.deleteDownload(globalKey);
          if (_canUseDetail && context.mounted) showSuccessSnackBar(context, t.downloads.downloadDeleted);
        }
      }

      if (!canDownloadMore) {
        await confirmAndDelete();
        return;
      }

      final client = _getMediaClientForMetadata(context);
      if (client == null) return;
      await queueDownloadWithFeedback(
        context,
        metadata: metadata,
        client: client,
        downloadProvider: downloadProvider,
        onDelete: confirmAndDelete,
      );
      return;
    }

    final client = _getMediaClientForMetadata(context);
    if (client == null) return;

    await queueDownloadWithFeedback(context, metadata: metadata, client: client, downloadProvider: downloadProvider);
  }

  Widget _buildDownloadButton(
    MediaItem metadata,
    ButtonStyle Function({Color? foregroundColor, EdgeInsetsGeometry? padding, required bool showFocus})
    actionButtonStyle,
    double tvScale, {
    bool showFocus = false,
  }) {
    return Consumer<DownloadProvider>(
      builder: (context, downloadProvider, _) {
        final iconSize = PlatformDetector.isTV() ? 21.0 * tvScale : 20.0;
        final spec = _downloadButtonSpec(context, downloadProvider, metadata, iconSize: iconSize);
        return IconButton.filledTonal(
          onPressed: spec.interactive ? () => unawaited(_handleDownloadButtonPressed(context, metadata)) : null,
          icon: spec.icon,
          tooltip: spec.tooltip,
          iconSize: iconSize,
          style: actionButtonStyle(foregroundColor: spec.foregroundColor, showFocus: showFocus),
        );
      },
    );
  }

  /// Presentation of the download button for the item's current download
  /// state, in precedence order: queueing → queued → downloading → paused →
  /// failed → cancelled → partial → downloaded → not downloaded. The first
  /// three are non-interactive; [_handleDownloadButtonPressed] handles the rest.
  _DownloadButtonSpec _downloadButtonSpec(
    BuildContext context,
    DownloadProvider downloadProvider,
    MediaItem metadata, {
    required double iconSize,
  }) {
    final globalKey = metadata.globalKey;
    final ruleKey = _syncRuleKeyForMetadata(context, downloadProvider, metadata);
    final progress = downloadProvider.getProgress(globalKey);
    final currentFile = progress?.currentFile;

    if (debugLoggingEnabled && progress != null) {
      appLogger.d('UI rebuilding for $globalKey: status=${progress.status}, progress=${progress.progress}%');
    }

    // Queueing (building download queue)
    if (downloadProvider.isQueueing(globalKey)) {
      return _DownloadButtonSpec(icon: LoadingIndicatorBox(size: iconSize), interactive: false);
    }

    // Queued (waiting to download)
    if (progress?.status == DownloadStatus.queued) {
      return _DownloadButtonSpec(
        icon: const AppIcon(Symbols.schedule_rounded, fill: 1),
        tooltip: currentFile != null && currentFile.contains('episodes')
            ? t.downloads.queuedFilesTooltip(files: currentFile)
            : t.downloads.queuedTooltip,
        interactive: false,
      );
    }

    // Downloading (active download); the tooltip carries the episode count
    // for shows/seasons.
    if (progress?.status == DownloadStatus.downloading) {
      return _DownloadButtonSpec(
        icon: _buildRadialProgress(progress?.progressPercent),
        tooltip: currentFile != null && currentFile.contains('episodes')
            ? t.downloads.downloadingFilesTooltip(files: currentFile)
            : t.downloads.downloadingTooltip,
        interactive: false,
      );
    }

    // Paused (can resume)
    if (progress?.status == DownloadStatus.paused) {
      return _DownloadButtonSpec(
        icon: const AppIcon(Symbols.pause_circle_outline_rounded, fill: 1),
        tooltip: t.downloads.resumeDownload,
        foregroundColor: RetroColors.pick(context, retro: RetroColors.violet, other: Colors.amber),
      );
    }

    // Failed (can retry)
    if (progress?.status == DownloadStatus.failed) {
      return _DownloadButtonSpec(
        icon: const AppIcon(Symbols.error_outline_rounded, fill: 1),
        tooltip: t.downloads.retryDownload,
        foregroundColor: Colors.red,
      );
    }

    // Cancelled (can delete or retry)
    if (progress?.status == DownloadStatus.cancelled) {
      return _DownloadButtonSpec(
        icon: const AppIcon(Symbols.cancel_rounded, fill: 1),
        tooltip: t.downloads.cancelledDownload,
        foregroundColor: Colors.grey,
      );
    }

    // A sync rule shows the same icon whether the download is partial (its
    // normal state) or complete; only the tooltip differs.
    _DownloadButtonSpec syncRuleSpec({required bool complete}) {
      final syncRule = downloadProvider.getSyncRule(ruleKey);
      final isEnabled = syncRule?.enabled ?? true;
      final keepStatus = t.downloads.keepNUnwatched(count: syncRule?.episodeCount.toString() ?? '?');
      final String tooltip;
      if (complete) {
        tooltip = keepStatus;
      } else if (currentFile != null) {
        tooltip = t.downloads.syncingFile(file: currentFile, status: keepStatus);
      } else {
        tooltip = t.downloads.keepSynced;
      }
      return _DownloadButtonSpec(
        icon: AppIcon(isEnabled ? Symbols.sync_rounded : Symbols.sync_disabled_rounded, fill: 1),
        tooltip: tooltip,
        foregroundColor: isEnabled ? RetroColors.pick(context, retro: RetroColors.cyan, other: Colors.teal) : Colors.grey,
      );
    }

    // Partial download (some episodes downloaded, not all)
    if (progress?.status == DownloadStatus.partial) {
      if (downloadProvider.hasSyncRule(ruleKey)) return syncRuleSpec(complete: false);
      return _DownloadButtonSpec(
        icon: const AppIcon(Symbols.downloading_rounded, fill: 1),
        tooltip: currentFile != null
            ? t.downloads.downloadedFileClickToComplete(file: currentFile)
            : t.downloads.partialDownloadClickToComplete,
        foregroundColor: RetroColors.pick(context, retro: RetroColors.cyan, other: Colors.orange),
      );
    }

    // Downloaded/complete (can delete)
    if (downloadProvider.isDownloaded(globalKey)) {
      if (downloadProvider.hasSyncRule(ruleKey)) return syncRuleSpec(complete: true);
      // Shows/seasons may have more episodes to fetch; movies/episodes don't.
      final canDownloadMore = metadata.isShow || metadata.isSeason;
      return _DownloadButtonSpec(
        icon: const AppIcon(Symbols.download_rounded, fill: 1),
        tooltip: canDownloadMore ? t.downloads.manage : t.downloads.deleteDownload,
        foregroundColor: RetroColors.pick(context, retro: RetroColors.cyan, other: Colors.orange),
      );
    }

    // Not downloaded (default - can download)
    return _DownloadButtonSpec(
      icon: const AppIcon(Symbols.download_rounded, fill: 1),
      tooltip: t.downloads.downloadNow,
    );
  }
}

