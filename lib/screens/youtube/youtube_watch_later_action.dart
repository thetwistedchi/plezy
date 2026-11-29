import 'package:flutter/material.dart';

import '../../services/youtube/youtube_account_watch_later.dart';
import '../../services/youtube/youtube_service.dart';
import '../../services/youtube/youtube_watchlist.dart';
import 'youtube_strings.dart';

/// Fork: adds [video] to the account's Watch later on youtube.com, with a
/// note while it runs (a few seconds in the background view) and when done.
/// When it worked, the video goes on the app's watchlist, too.
Future<void> addToYouTubeWatchLater(BuildContext context, YouTubeVideo video) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.showSnackBar(SnackBar(content: Text(YtStrings.accountWatchLaterAdding)));
  final ok = await YouTubeAccountWatchLater.instance.add(video);
  // Also on the app's own watchlist.
  if (ok) await YouTubeWatchlist.instance.add(video);
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(ok ? YtStrings.accountWatchLaterAdded : YtStrings.accountWatchLaterFailed)));
}
