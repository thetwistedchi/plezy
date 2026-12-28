import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../theme/retrowave_colors.dart';
import '../../utils/platform_detector.dart';
import '../../widgets/app_icon.dart';
import 'youtube_linkified_text.dart';
import 'youtube_strings.dart';

/// The video description beside the player, with clickable links and
/// timestamps that seek.
class YouTubeDescriptionPanel extends StatelessWidget {
  const YouTubeDescriptionPanel({
    super.key,
    required this.title,
    required this.description,
    required this.onSeek,
    required this.onClose,
  });

  final String title;
  final String? description;
  final ValueChanged<double> onSeek;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final chrome = PlayerChrome.of(context);
    final text = description?.trim() ?? '';
    return DecoratedBox(
      decoration: BoxDecoration(
        color: chrome.panel,
        border: Border(left: BorderSide(color: chrome.outline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 8, 10),
            child: Row(
              children: [
                Text(
                  YtStrings.description,
                  style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                IconButton(
                  tooltip: YtStrings.close,
                  onPressed: onClose,
                  icon: const AppIcon(Symbols.close_rounded, color: Colors.white),
                ),
              ],
            ),
          ),
          Expanded(
            child: description == null
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : _RemoteScroll(
                    builder: (controller) => ListView(
                      controller: controller,
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                      children: [
                        Text(
                          title,
                          style: TextStyle(color: chrome.text, fontSize: 16, fontWeight: FontWeight.w600, height: 1.3),
                        ),
                        const SizedBox(height: 12),
                        if (text.isEmpty)
                          Text(YtStrings.noDescription, style: const TextStyle(color: Colors.white54))
                        else
                          YouTubeLinkifiedText(
                            text,
                            style: TextStyle(color: chrome.text, fontSize: 14, height: 1.45),
                            onSeek: onSeek,
                          ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Fork: the text takes the selection when the panel opens, so a remote
/// can read it: Up/Down scroll (Back closes the panel, in the player).
class _RemoteScroll extends StatefulWidget {
  const _RemoteScroll({required this.builder});

  final Widget Function(ScrollController controller) builder;

  @override
  State<_RemoteScroll> createState() => _RemoteScrollState();
}

class _RemoteScrollState extends State<_RemoteScroll> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final step = key == LogicalKeyboardKey.arrowDown
        ? 1
        : key == LogicalKeyboardKey.arrowUp
        ? -1
        : 0;
    if (step == 0 || !_controller.hasClients) return KeyEventResult.ignored;
    final position = _controller.position;
    final target = (position.pixels + step * position.viewportDimension * 0.6).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    unawaited(_controller.animateTo(target, duration: const Duration(milliseconds: 180), curve: Curves.easeOut));
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.builder(_controller);
    // Only for a remote; with a keyboard the arrows stay with the player.
    if (!PlatformDetector.isTV()) return list;
    return Focus(autofocus: true, onKeyEvent: _onKey, child: list);
  }
}
