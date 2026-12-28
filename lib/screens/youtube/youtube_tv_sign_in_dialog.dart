// Fork: dialog that starts the TV-style code sign-in right away (Android,
// where the YouTube player can't sign in itself).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/youtube/youtube_account_history.dart';
import '../../services/youtube/youtube_account_watch_later.dart';
import '../../services/youtube/youtube_tv_account.dart';
import '../../theme/mono_tokens.dart';
import '../../theme/player_style.dart';
import '../../utils/platform_detector.dart';
import '../../widgets/app_icon.dart';
import 'youtube_strings.dart';

/// Shows the code dialog and starts the sign-in; true when it succeeded.
Future<bool> showYouTubeTvSignIn(BuildContext context) async {
  final result = await showDialog<bool>(context: context, builder: (_) => const _TvSignInDialog());
  return result ?? false;
}

class _TvSignInDialog extends StatefulWidget {
  const _TvSignInDialog();

  @override
  State<_TvSignInDialog> createState() => _TvSignInDialogState();
}

class _TvSignInDialogState extends State<_TvSignInDialog> {
  final _account = YouTubeTvAccount.instance;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _account.cancelSignIn();
    super.dispose();
  }

  Future<void> _start() async {
    if (_error != null) setState(() => _error = null);
    final error = await _account.signIn();
    if (!mounted) return;
    if (error == null) {
      unawaited(YouTubeAccountWatchLater.instance.refresh());
      unawaited(YouTubeAccountHistory.instance.refresh());
      Navigator.of(context).pop(true);
      return;
    }
    if (error != 'Cancelled') setState(() => _error = error);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = tokens(context);
    final accent = playerActiveColor(context);
    return AlertDialog(
      title: Text(YtStrings.tvSignIn),
      content: ValueListenableBuilder<({String code, String url})?>(
        valueListenable: _account.pending,
        builder: (context, pending, _) {
          if (_error != null) {
            return Text(_error!, style: TextStyle(color: theme.colorScheme.error));
          }
          if (pending == null) {
            return const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()));
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(YtStrings.tvSignInEnterAt(pending.url), style: theme.textTheme.bodyMedium),
              YouTubeTvSignInLink(url: pending.url, code: pending.code),
              const SizedBox(height: 12),
              YouTubeTvSignInCode(code: pending.code, color: accent),
              const SizedBox(height: 8),
              Text(YtStrings.tvSignInWaiting, style: theme.textTheme.bodySmall?.copyWith(color: mono.textMuted)),
            ],
          );
        },
      ),
      actions: [
        if (_error != null) TextButton(onPressed: () => unawaited(_start()), child: Text(YtStrings.tvSignInButton)),
        TextButton(autofocus: true, onPressed: () => Navigator.of(context).pop(false), child: Text(YtStrings.cancel)),
      ],
    );
  }
}

/// Fork: the sign-in address as a link (not on a TV, which has no browser
/// to open it in): opens Google's page with the code already filled in.
class YouTubeTvSignInLink extends StatelessWidget {
  const YouTubeTvSignInLink({super.key, required this.url, required this.code});

  final String url;
  final String code;

  @override
  Widget build(BuildContext context) {
    if (PlatformDetector.isTV()) return const SizedBox.shrink();
    final base = Uri.tryParse(url.startsWith('http') ? url : 'https://$url');
    if (base == null) return const SizedBox.shrink();
    final link = base.replace(queryParameters: {...base.queryParameters, 'user_code': code});
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)),
        onPressed: () => unawaited(launchUrl(link, mode: LaunchMode.externalApplication)),
        icon: const AppIcon(Symbols.open_in_new_rounded, size: 18),
        label: Text(url),
      ),
    );
  }
}

/// Fork: the sign-in code; a click (or OK) copies it to the clipboard.
class YouTubeTvSignInCode extends StatelessWidget {
  const YouTubeTvSignInCode({super.key, required this.code, required this.color});

  final String code;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: YtStrings.copyCode,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () async {
          await Clipboard.setData(ClipboardData(text: code));
          if (context.mounted) {
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(YtStrings.codeCopied)));
          }
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                code,
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: 4,
                  color: color,
                ),
              ),
              const SizedBox(width: 10),
              AppIcon(Symbols.content_copy_rounded, size: 20, color: color),
            ],
          ),
        ),
      ),
    );
  }
}
