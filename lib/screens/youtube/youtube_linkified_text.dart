import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'youtube_strings.dart';

/// Fork: where YouTube links in a description or comment go inside the
/// app (the player provides it): a video plays there, a channel opens its
/// page. Without it, links open in the browser.
class YouTubeLinkScope extends InheritedWidget {
  const YouTubeLinkScope({super.key, required this.onVideo, required this.onChannel, required super.child});

  final void Function(String videoId, double start) onVideo;
  final void Function(String link) onChannel;

  static YouTubeLinkScope? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<YouTubeLinkScope>();

  @override
  bool updateShouldNotify(YouTubeLinkScope oldWidget) => false;
}

/// A video id and start (seconds) of a YouTube video link, or null.
({String id, double start})? youTubeVideoLink(Uri uri) {
  final host = uri.host.toLowerCase().replaceFirst('www.', '').replaceFirst('m.', '');
  String? id;
  if (host == 'youtu.be' && uri.pathSegments.isNotEmpty) {
    id = uri.pathSegments.first;
  } else if (host == 'youtube.com' || host == 'music.youtube.com') {
    final segments = uri.pathSegments;
    if (segments.isNotEmpty && segments.first == 'watch') {
      id = uri.queryParameters['v'];
    } else if (segments.length >= 2 && const {'shorts', 'live', 'embed', 'v'}.contains(segments.first)) {
      id = segments[1];
    }
  }
  if (id == null || !RegExp(r'^[\w-]{11}$').hasMatch(id)) return null;
  return (id: id, start: _startOf(uri.queryParameters['t'] ?? uri.queryParameters['start']));
}

/// "90", "90s", "1m30s", "1h2m3s".
double _startOf(String? t) {
  if (t == null || t.isEmpty) return 0;
  final plain = int.tryParse(t.replaceAll('s', ''));
  if (plain != null && !t.contains(RegExp('[hm]'))) return plain.toDouble();
  var total = 0;
  for (final m in RegExp(r'(\d+)([hms])').allMatches(t)) {
    final n = int.parse(m.group(1)!);
    total += switch (m.group(2)) {
      'h' => n * 3600,
      'm' => n * 60,
      _ => n,
    };
  }
  return total.toDouble();
}

/// Whether the link is a YouTube channel page (@handle, /channel/, /c/, /user/).
bool isYouTubeChannelLink(Uri uri) {
  final host = uri.host.toLowerCase().replaceFirst('www.', '').replaceFirst('m.', '');
  if (host != 'youtube.com') return false;
  final segments = uri.pathSegments;
  if (segments.isEmpty) return false;
  return segments.first.startsWith('@') ||
      (segments.length >= 2 && const {'channel', 'c', 'user'}.contains(segments.first));
}

/// Fork: text with clickable links (open in the browser) and timestamps
/// such as 1:23 or 1:02:03 (jump there in the video), for descriptions and
/// comments.
class YouTubeLinkifiedText extends StatefulWidget {
  const YouTubeLinkifiedText(this.text, {super.key, required this.style, this.onSeek, this.linkColor});

  final String text;
  final TextStyle style;
  final ValueChanged<double>? onSeek;
  final Color? linkColor;

  @override
  State<YouTubeLinkifiedText> createState() => _YouTubeLinkifiedTextState();
}

class _YouTubeLinkifiedTextState extends State<YouTubeLinkifiedText> {
  static final _pattern = RegExp(r'(https?://[^\s<>"]+)|(\b(?:\d{1,2}:)?\d{1,2}:\d{2}\b)');
  final List<TapGestureRecognizer> _recognizers = [];

  /// A link: YouTube videos and channels open in the app (when the player
  /// offers it), the rest in the browser; a right click offers copy and the
  /// browser.
  TapGestureRecognizer _linkRecognizer(Uri uri) {
    final scope = YouTubeLinkScope.of(context);
    final video = youTubeVideoLink(uri);
    VoidCallback open = () => launchUrl(uri, mode: LaunchMode.externalApplication);
    if (scope != null && video != null) {
      open = () => scope.onVideo(video.id, video.start);
    } else if (scope != null && isYouTubeChannelLink(uri)) {
      open = () => scope.onChannel(uri.toString());
    }
    return TapGestureRecognizer()
      ..onTap = open
      ..onSecondaryTapUp = (details) {
        _linkMenuAt = DateTime.now();
        unawaited(_linkMenu(uri, details.globalPosition));
      };
  }

  DateTime _linkMenuAt = DateTime(0);

  Future<void> _linkMenu(Uri uri, Offset position) async {
    // The text's own menu (copy, select all) gives way to the link's.
    ContextMenuController.removeAny();
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(position & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        PopupMenuItem(value: 'copy', child: Text(YtStrings.copyLink)),
        PopupMenuItem(value: 'browser', child: Text(YtStrings.openInExternalBrowser)),
      ],
    );
    if (choice == 'copy') {
      await Clipboard.setData(ClipboardData(text: uri.toString()));
    } else if (choice == 'browser') {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    super.dispose();
  }

  static double? _seconds(String stamp) {
    final parts = stamp.split(':').map(int.tryParse).toList();
    if (parts.any((p) => p == null)) return null;
    var total = 0;
    for (final p in parts) {
      total = total * 60 + p!;
    }
    return total.toDouble();
  }

  List<InlineSpan> _spans() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
    final link = widget.style.copyWith(
      color: widget.linkColor ?? const Color(0xFF22D2EB),
      decoration: TextDecoration.underline,
      decorationColor: (widget.linkColor ?? const Color(0xFF22D2EB)).withValues(alpha: 0.6),
    );
    final spans = <InlineSpan>[];
    var last = 0;
    for (final m in _pattern.allMatches(widget.text)) {
      final url = m.group(1);
      final stamp = m.group(2);
      VoidCallback? onTap;
      if (url != null) {
        // Trailing punctuation belongs to the sentence, not the link.
        final clean = url.replaceFirst(RegExp(r'[.,;:!?)\]]+$'), '');
        final uri = Uri.tryParse(clean);
        if (uri == null) continue;
        spans.add(TextSpan(text: widget.text.substring(last, m.start)));
        final r = _linkRecognizer(uri);
        _recognizers.add(r);
        spans.add(TextSpan(text: clean, style: link, recognizer: r));
        last = m.start + clean.length;
        continue;
      } else if (stamp != null && widget.onSeek != null) {
        final s = _seconds(stamp);
        if (s != null) onTap = () => widget.onSeek!(s);
      }
      if (onTap == null) continue;
      spans.add(TextSpan(text: widget.text.substring(last, m.start)));
      final r = TapGestureRecognizer()..onTap = onTap;
      _recognizers.add(r);
      spans.add(TextSpan(text: m.group(0), style: link, recognizer: r));
      last = m.end;
    }
    spans.add(TextSpan(text: widget.text.substring(last)));
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    return SelectableText.rich(
      TextSpan(style: widget.style, children: _spans()),
      contextMenuBuilder: (context, state) {
        if (DateTime.now().difference(_linkMenuAt) < const Duration(milliseconds: 500)) return const SizedBox.shrink();
        return AdaptiveTextSelectionToolbar.editableText(editableTextState: state);
      },
    );
  }
}
