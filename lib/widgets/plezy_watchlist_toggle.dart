import 'package:flutter/widgets.dart';

import '../i18n/retro_strings.dart';
import '../media/media_item.dart';
import '../services/retrowave/plezy_watchlist.dart';
import '../utils/app_logger.dart';
import '../utils/snackbar_helper.dart';

/// Fork: puts [item] on the Plezy watchlist or takes it off, with a message.
Future<void> setOnPlezyWatchlist(BuildContext context, MediaItem item, {required bool listed}) async {
  try {
    await PlezyWatchlist.instance.setListed(context, item, listed: listed);
    if (!context.mounted) return;
    showSuccessSnackBar(context, listed ? RetroStrings.watchlistAdded : RetroStrings.watchlistRemoved);
  } catch (e, st) {
    appLogger.w('Plezy watchlist update failed', error: e, stackTrace: st);
    if (context.mounted) showErrorSnackBar(context, RetroStrings.watchlistFailed);
  }
}
