import 'package:flutter/material.dart';

import '../../services/youtube/youtube_account_watch_later.dart';
import '../../services/youtube/youtube_service.dart';
import 'youtube_strings.dart';

/// Fork: adds [video] to the account's Watch later on youtube.com, with a
/// note while it runs (a few seconds in the background view) and when done.
Future<void> addToYouTubeWatchLater(BuildContext context, YouTubeVideo video) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.showSnackBar(SnackBar(content: Text(YtStrings.accountWatchLaterAdding)));
  final ok = await YouTubeAccountWatchLater.instance.add(video);
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(ok ? YtStrings.accountWatchLaterAdded : YtStrings.accountWatchLaterFailed)));
}

/// Fork: removes [video] from the account's Watch later on youtube.com (and
/// from the list here), with a note when that failed.
Future<void> removeFromYouTubeWatchLater(BuildContext context, YouTubeVideo video) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final ok = await YouTubeAccountWatchLater.instance.remove(video.id);
  if (!ok) messenger?.showSnackBar(SnackBar(content: Text(YtStrings.accountWatchLaterRemoveFailed)));
}
