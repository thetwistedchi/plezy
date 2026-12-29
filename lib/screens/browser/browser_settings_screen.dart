import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart' show FileType;
import 'package:material_symbols_icons/symbols.dart';

import '../../i18n/retro_strings.dart';
import '../../services/browser/browser_bookmarks.dart';
import '../../services/browser/browser_controller.dart';
import '../../services/browser/browser_history.dart';
import '../../services/browser/browser_native.dart';
import '../../services/browser/browser_settings.dart';
import '../../services/file_picker_service.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/platform_detector.dart';
import '../../theme/player_style.dart';
import '../../widgets/app_icon.dart';
import '../../services/browser/browser_extensions.dart';
import 'browser_icon.dart';

/// Options of the in-app browser.
class BrowserSettingsScreen extends StatefulWidget {
  const BrowserSettingsScreen({super.key});

  @override
  State<BrowserSettingsScreen> createState() => _BrowserSettingsScreenState();
}

class _BrowserSettingsScreenState extends State<BrowserSettingsScreen> {
  Future<void> _importBookmarks(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final picked = await FilePickerService.instance.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['html', 'htm'],
        withData: true,
      );
      final file = picked?.files.single;
      final bytes = file?.bytes ?? (file?.path != null ? await File(file!.path!).readAsBytes() : null);
      if (bytes == null) return;
      await BrowserBookmarks.instance.load();
      final added = await BrowserBookmarks.instance.importHtml(utf8.decode(bytes, allowMalformed: true));
      messenger.showSnackBar(SnackBar(content: Text(RetroStrings.bookmarksImported(added))));
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(RetroStrings.bookmarksImportFailed)));
    }
  }

  final _settings = BrowserSettings.instance;
  late final _customSearch = TextEditingController(text: _settings.customSearch);
  late final _customNewTab = TextEditingController(text: _settings.customNewTab);
  final _cacheLimit = TextEditingController();
  int? _cacheBytes;
  bool _clearing = false;
  bool _clearingSiteData = false;

  Future<void> _clearSiteData() async {
    setState(() => _clearingSiteData = true);
    try {
      await BrowserController.instance.clearSiteData();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(RetroStrings.siteDataDeleted)));
      }
    } finally {
      if (mounted) setState(() => _clearingSiteData = false);
    }
  }

  static const _suspendChoices = [1, 2, 5, 10, 15, 30, 60, 0];
  static const _recentChoices = [5, 10, 15, 20, 30];

  @override
  void initState() {
    super.initState();
    unawaited(
      _settings.load().then((_) {
        if (mounted) _cacheLimit.text = '${_settings.cacheLimitMb}';
      }),
    );
    unawaited(_loadCacheSize());
  }

  Future<void> _loadCacheSize() async {
    final bytes = await BrowserNative.cacheSize();
    if (mounted) setState(() => _cacheBytes = bytes);
  }

  Future<void> _saveCacheLimit() async {
    final value = int.tryParse(_cacheLimit.text.trim());
    if (value != null) await _settings.update(cacheLimitMb: value);
    _cacheLimit.text = '${_settings.cacheLimitMb}';
  }

  void _showMessage(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _clearCache() async {
    setState(() => _clearing = true);
    try {
      await BrowserController.instance.clearCache();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(RetroStrings.browserCacheCleared)));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _clearing = false);
      await _loadCacheSize();
    }
  }

  @override
  void dispose() {
    _customSearch.dispose();
    _customNewTab.dispose();
    _cacheLimit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Shown inside a browser tab (plezy://settings), so no app bar.
    return ListenableBuilder(
      listenable: _settings,
      builder: (context, _) {
        if (!_settings.isLoaded) return const Center(child: CircularProgressIndicator());
        final engine = _settings.searchEngine;
        final newTab = _settings.newTabPage;
        return ListView(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 8, 4, 20),
                      child: Text(RetroStrings.browserSettings, style: Theme.of(context).textTheme.headlineSmall),
                    ),
                    _SectionTitle(RetroStrings.adblock),
                    _Card(
                      children: [
                        ListTile(
                          leading: const BrowserIcon(Symbols.shield_rounded, size: 22),
                          title: Text(RetroStrings.filterLists),
                          subtitle: Text(RetroStrings.adblockDescription),
                          trailing: const BrowserIcon(Symbols.chevron_right_rounded, size: 20),
                          onTap: () =>
                              unawaited(BrowserController.instance.openInternal(BrowserController.filtersPage)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _SectionTitle(RetroStrings.searchEngine),
                    _Card(
                      children: [
                        ListTile(
                          title: Text(RetroStrings.searchEngine),
                          trailing: DropdownButton<BrowserSearchEngine>(
                            value: engine,
                            underline: const SizedBox.shrink(),
                            items: [
                              for (final e in BrowserSearchEngine.values)
                                DropdownMenuItem(
                                  value: e,
                                  child: Text(
                                    e == BrowserSearchEngine.custom ? RetroStrings.customSearchEngine : e.label,
                                  ),
                                ),
                            ],
                            onChanged: (v) {
                              if (v != null) unawaited(_settings.update(searchEngine: v));
                            },
                          ),
                        ),
                        if (engine == BrowserSearchEngine.custom)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                            child: TextField(
                              controller: _customSearch,
                              decoration: InputDecoration(
                                hintText: 'https://example.com/search?q=%s',
                                helperText: RetroStrings.customSearchHint,
                              ),
                              onChanged: (v) => unawaited(_settings.update(customSearch: v.trim())),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _SectionTitle(RetroStrings.newTabPageSetting),
                    _Card(
                      children: [
                        // Fork: bookmarks bar under the address bar.
                        SwitchListTile(
                          title: Text(RetroStrings.bookmarksBar),
                          subtitle: Text(RetroStrings.bookmarksBarHint),
                          value: _settings.bookmarksBar,
                          onChanged: (v) => unawaited(_settings.update(bookmarksBar: v)),
                        ),
                        ListTile(
                          title: Text(RetroStrings.newTabPageSetting),
                          trailing: DropdownButton<BrowserNewTabPage>(
                            value: newTab,
                            underline: const SizedBox.shrink(),
                            items: [
                              DropdownMenuItem(value: BrowserNewTabPage.recent, child: Text(RetroStrings.newTabRecent)),
                              DropdownMenuItem(value: BrowserNewTabPage.blank, child: Text(RetroStrings.newTabBlank)),
                              DropdownMenuItem(value: BrowserNewTabPage.custom, child: Text(RetroStrings.newTabCustom)),
                            ],
                            onChanged: (v) {
                              if (v != null) unawaited(_settings.update(newTabPage: v));
                            },
                          ),
                        ),
                        if (newTab == BrowserNewTabPage.recent)
                          ListTile(
                            title: Text(RetroStrings.recentCount),
                            trailing: DropdownButton<int>(
                              value: _recentChoices.contains(_settings.recentCount) ? _settings.recentCount : 10,
                              underline: const SizedBox.shrink(),
                              items: [for (final n in _recentChoices) DropdownMenuItem(value: n, child: Text('$n'))],
                              onChanged: (v) {
                                if (v != null) unawaited(_settings.update(recentCount: v));
                              },
                            ),
                          ),
                        SwitchListTile(
                          title: Text(RetroStrings.keepHistory),
                          subtitle: Text(RetroStrings.keepHistoryDescription),
                          value: _settings.keepHistory,
                          onChanged: (v) async {
                            await _settings.update(keepHistory: v);
                            await BrowserHistory.instance.persistChanged();
                          },
                        ),
                        ListTile(
                          title: Text(RetroStrings.clearHistory),
                          subtitle: Text(RetroStrings.historyDescription),
                          trailing: OutlinedButton(
                            onPressed: () async {
                              await BrowserHistory.instance.clear();
                              if (context.mounted) {
                                ScaffoldMessenger.of(
                                  context,
                                ).showSnackBar(SnackBar(content: Text(RetroStrings.historyCleared)));
                              }
                            },
                            child: Text(RetroStrings.clearHistory),
                          ),
                        ),
                        // Fork: bookmarks from another browser's HTML export.
                        ListTile(
                          title: Text(RetroStrings.importBookmarks),
                          subtitle: Text(RetroStrings.importBookmarksDescription),
                          trailing: OutlinedButton(
                            onPressed: () => unawaited(_importBookmarks(context)),
                            child: Text(RetroStrings.importAction),
                          ),
                        ),
                        if (newTab == BrowserNewTabPage.custom)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                            child: TextField(
                              controller: _customNewTab,
                              decoration: const InputDecoration(hintText: 'https://'),
                              onChanged: (v) => unawaited(_settings.update(customNewTab: v.trim())),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _SectionTitle(RetroStrings.browser),
                    _Card(
                      children: [
                        ListTile(
                          title: Text(RetroStrings.suspendTabs),
                          subtitle: Text(RetroStrings.suspendDescription),
                          trailing: DropdownButton<int>(
                            value: _suspendChoices.contains(_settings.suspendMinutes) ? _settings.suspendMinutes : 5,
                            underline: const SizedBox.shrink(),
                            items: [
                              for (final m in _suspendChoices)
                                DropdownMenuItem(value: m, child: Text(RetroStrings.suspendAfter(m))),
                            ],
                            onChanged: (v) {
                              if (v != null) unawaited(_settings.update(suspendMinutes: v));
                            },
                          ),
                        ),
                        SwitchListTile(
                          title: Text(RetroStrings.keepPlayingAwake),
                          value: _settings.keepPlayingAwake,
                          onChanged: (v) => unawaited(_settings.update(keepPlayingAwake: v)),
                        ),
                        if (Platform.isAndroid && PlatformDetector.isTV())
                          SwitchListTile(
                            title: Text(RetroStrings.tvPointer),
                            subtitle: Text(RetroStrings.tvPointerDescription),
                            value: _settings.tvPointer,
                            onChanged: (v) => unawaited(BrowserController.instance.setTvPointer(v)),
                          ),
                        SwitchListTile(
                          title: Text(RetroStrings.restoreTabs),
                          subtitle: Text(RetroStrings.restoreTabsDescription),
                          value: _settings.restoreTabs,
                          onChanged: (v) => unawaited(_settings.update(restoreTabs: v)),
                        ),
                        SwitchListTile(
                          title: Text(RetroStrings.httpsUpgrade),
                          subtitle: Text(RetroStrings.httpsUpgradeDescription),
                          value: _settings.httpsUpgrade,
                          onChanged: (v) {
                            unawaited(_settings.update(httpsUpgrade: v));
                            unawaited(BrowserController.instance.setHttpsUpgrade(v));
                          },
                        ),
                        // Fork: a way around graphics drivers that crash with
                        // web videos. WebView2 only: Android's WebView has no
                        // such switch.
                        if (Platform.isWindows)
                          SwitchListTile(
                            title: Text(RetroStrings.hardwareVideo),
                            subtitle: Text(RetroStrings.hardwareVideoHint),
                            value: _settings.hardwareVideo,
                            onChanged: (v) async {
                              final applied = await BrowserController.instance.setHardwareVideo(v);
                              if (!applied) _showMessage(RetroStrings.hardwareVideoLater);
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _SectionTitle(RetroStrings.browserCache),
                    _Card(
                      children: [
                        // Android's WebView has no cache limit.
                        if (!Platform.isAndroid)
                          ListTile(
                            leading: AppIcon(Symbols.storage_rounded, color: tokens(context).textMuted),
                            title: Text(RetroStrings.browserCacheLimit),
                            subtitle: Text(RetroStrings.browserCacheLimitDescription),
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
                          leading: AppIcon(Symbols.cleaning_services_rounded, color: tokens(context).textMuted),
                          title: Text(RetroStrings.browserCache),
                          subtitle: Text(RetroStrings.browserCacheUsed(RetroStrings.fileSize(_cacheBytes ?? 0))),
                          trailing: OutlinedButton(
                            onPressed: _clearing ? null : () => unawaited(_clearCache()),
                            child: _clearing
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : Text(RetroStrings.clearBrowserCache),
                          ),
                        ),
                      ],
                    ),
                    // Android saves downloads to its Downloads folder.
                    if (!Platform.isAndroid) ...[
                      const SizedBox(height: 24),
                      _SectionTitle(RetroStrings.downloadSection),
                      _Card(
                        children: [
                          ListTile(
                            title: Text(RetroStrings.downloadFolder),
                            subtitle: Text(
                              _settings.downloadFolder.isEmpty
                                  ? RetroStrings.downloadFolderDefault
                                  : _settings.downloadFolder,
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_settings.downloadFolder.isNotEmpty)
                                  TextButton(
                                    onPressed: () => unawaited(_settings.update(downloadFolder: '')),
                                    child: Text(RetroStrings.reset),
                                  ),
                                OutlinedButton(
                                  onPressed: () async {
                                    final dir = await FilePickerService.instance.getDirectoryPath(
                                      dialogTitle: RetroStrings.downloadFolder,
                                    );
                                    if (dir != null) await _settings.update(downloadFolder: dir);
                                  },
                                  child: Text(RetroStrings.change),
                                ),
                              ],
                            ),
                          ),
                          SwitchListTile(
                            title: Text(RetroStrings.askWhereToSave),
                            value: _settings.askWhereToSave,
                            onChanged: (v) => unawaited(_settings.update(askWhereToSave: v)),
                          ),
                          ListTile(
                            title: Text(RetroStrings.videoFolder),
                            subtitle: Text(
                              _settings.videoFolder.isEmpty ? RetroStrings.videoFolderDefault : _settings.videoFolder,
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_settings.videoFolder.isNotEmpty)
                                  TextButton(
                                    onPressed: () => unawaited(_settings.update(videoFolder: '')),
                                    child: Text(RetroStrings.reset),
                                  ),
                                OutlinedButton(
                                  onPressed: () async {
                                    final dir = await FilePickerService.instance.getDirectoryPath(
                                      dialogTitle: RetroStrings.videoFolder,
                                    );
                                    if (dir != null) await _settings.update(videoFolder: dir);
                                  },
                                  child: Text(RetroStrings.change),
                                ),
                              ],
                            ),
                          ),
                          if (Platform.isWindows)
                            SwitchListTile(
                              title: Text(RetroStrings.convertVideos),
                              subtitle: Text(RetroStrings.convertVideosHint),
                              value: _settings.convertVideos,
                              onChanged: (v) => unawaited(_settings.update(convertVideos: v)),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 24),
                    _SectionTitle(RetroStrings.darkMode),
                    _Card(
                      children: [
                        SwitchListTile(
                          title: Text(RetroStrings.darkMode),
                          subtitle: Text(RetroStrings.darkModeDescription),
                          value: _settings.darkMode,
                          onChanged: (v) => unawaited(BrowserController.instance.setDarkMode(enabled: v)),
                        ),
                        if (_settings.darkMode) ...[
                          BrowserSliderTile(
                            label: RetroStrings.darkBrightness,
                            value: _settings.darkBrightness,
                            onChanged: (v) => unawaited(BrowserController.instance.setDarkMode(brightness: v)),
                          ),
                          BrowserSliderTile(
                            label: RetroStrings.darkContrast,
                            value: _settings.darkContrast,
                            onChanged: (v) => unawaited(BrowserController.instance.setDarkMode(contrast: v)),
                          ),
                          ListTile(
                            title: Text(RetroStrings.darkExcluded),
                            subtitle: _settings.darkExcluded.isEmpty ? Text(RetroStrings.darkExcludedEmpty) : null,
                          ),
                          for (final site in _settings.darkExcluded)
                            ListTile(
                              contentPadding: const EdgeInsets.only(left: 32, right: 16),
                              title: Text(site),
                              trailing: IconButton(
                                icon: const BrowserIcon(Symbols.close_rounded, size: 18),
                                tooltip: RetroStrings.delete,
                                onPressed: () => unawaited(BrowserController.instance.setDarkExcluded(site, false)),
                              ),
                            ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 24),
                    _SectionTitle(RetroStrings.trackingPrevention),
                    _Card(
                      children: [
                        ListTile(
                          title: Text(RetroStrings.trackingPrevention),
                          subtitle: Text(RetroStrings.trackingDescription),
                          trailing: DropdownButton<int>(
                            value: _settings.trackingLevel.clamp(0, 3),
                            underline: const SizedBox.shrink(),
                            items: [
                              for (final level in const [0, 1, 2, 3])
                                DropdownMenuItem(value: level, child: Text(RetroStrings.trackingLevel(level))),
                            ],
                            onChanged: (v) {
                              if (v != null) unawaited(BrowserController.instance.setTrackingLevel(v));
                            },
                          ),
                        ),
                        // Fork: third-party cookies (applies on the next app start).
                        // Windows only: on Android the tracking level above sets them.
                        if (Platform.isWindows)
                          SwitchListTile(
                            title: Text(RetroStrings.blockThirdPartyCookies),
                            subtitle: Text(RetroStrings.blockThirdPartyCookiesHint),
                            value: _settings.blockThirdPartyCookies,
                            onChanged: (v) => unawaited(_settings.update(blockThirdPartyCookies: v)),
                          ),
                      ],
                    ),
                    if (BrowserExtensions.supported) ...[
                      const SizedBox(height: 24),
                      _SectionTitle(RetroStrings.extensions),
                      _ExtensionsCard(onMessage: _showMessage),
                    ],
                    const SizedBox(height: 24),
                    _SectionTitle(RetroStrings.siteData),
                    _Card(
                      children: [
                        ListTile(
                          title: Text(RetroStrings.siteData),
                          subtitle: Text(RetroStrings.siteDataDescription),
                          trailing: OutlinedButton(
                            onPressed: _clearingSiteData ? null : () => unawaited(_clearSiteData()),
                            child: _clearingSiteData
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : Text(RetroStrings.deleteSiteData),
                          ),
                        ),
                        SwitchListTile(
                          title: Text(RetroStrings.clearOnExit),
                          subtitle: Text(RetroStrings.clearOnExitDescription),
                          value: _settings.clearSiteDataOnExit,
                          onChanged: (v) => unawaited(_settings.update(clearSiteDataOnExit: v)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _SectionTitle(RetroStrings.sitePermissions),
                    _Card(
                      children: [
                        if (_settings.permissions.isEmpty)
                          ListTile(subtitle: Text(RetroStrings.sitePermissionsEmpty))
                        else
                          for (final entry in _settings.permissions.entries)
                            ListTile(
                              title: Text(entry.key.substring(0, entry.key.lastIndexOf('|'))),
                              subtitle: Text(
                                '${RetroStrings.permissionLabel(int.tryParse(entry.key.substring(entry.key.lastIndexOf('|') + 1)) ?? 0)}: '
                                '${entry.value ? RetroStrings.allowed : RetroStrings.blocked}',
                              ),
                              trailing: IconButton(
                                icon: const BrowserIcon(Symbols.close_rounded, size: 18),
                                tooltip: RetroStrings.delete,
                                onPressed: () {
                                  final i = entry.key.lastIndexOf('|');
                                  unawaited(
                                    _settings.setPermission(
                                      entry.key.substring(0, i),
                                      int.tryParse(entry.key.substring(i + 1)) ?? 0,
                                      null,
                                    ),
                                  );
                                },
                              ),
                            ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _SectionTitle(RetroStrings.popupSites),
                    _Card(
                      children: [
                        if (_settings.popupSites.isEmpty)
                          ListTile(subtitle: Text(RetroStrings.popupSitesEmpty))
                        else
                          for (final site in _settings.popupSites)
                            ListTile(
                              title: Text(site),
                              trailing: IconButton(
                                icon: const BrowserIcon(Symbols.close_rounded, size: 18),
                                tooltip: RetroStrings.delete,
                                onPressed: () => unawaited(BrowserController.instance.setPopupAllowed(site, false)),
                              ),
                            ),
                      ],
                    ),
                    // Fork: sites whose blocked pop-ups show no notice.
                    if (_settings.popupQuietSites.isNotEmpty) ...[
                      const SizedBox(height: 24),
                      _SectionTitle(RetroStrings.popupQuietSites),
                      _Card(
                        children: [
                          for (final site in _settings.popupQuietSites)
                            ListTile(
                              title: Text(site),
                              trailing: IconButton(
                                icon: const BrowserIcon(Symbols.close_rounded, size: 18),
                                tooltip: RetroStrings.delete,
                                onPressed: () => unawaited(_settings.setPopupQuiet(site, false)),
                              ),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 24),
                    _SectionTitle(RetroStrings.browserProtection),
                    _Card(children: [ListTile(subtitle: Text(RetroStrings.browserProtectionDescription))]),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Fork: the browser's extensions: Proton Pass and Proton VPN in one click,
/// others from a .crx/.zip file or an unpacked folder.
class _ExtensionsCard extends StatefulWidget {
  const _ExtensionsCard({required this.onMessage});

  final ValueChanged<String> onMessage;

  @override
  State<_ExtensionsCard> createState() => _ExtensionsCardState();
}

class _ExtensionsCardState extends State<_ExtensionsCard> {
  final _extensions = BrowserExtensions.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_extensions.refresh());
  }

  void _report(String? error) =>
      widget.onMessage(error == null ? RetroStrings.extensionAdded : '${RetroStrings.extensionFailed}: $error');

  Future<void> _checkUpdates() async {
    final found = await _extensions.checkUpdates(now: true);
    if (found == null) widget.onMessage(RetroStrings.extensionUpdateFailed);
    if (found == 0) widget.onMessage(RetroStrings.extensionUpdateNone);
  }

  /// Version, a waiting update, and what to know about it.
  static String _about(BrowserExtension e) => [
    if (e.version.isNotEmpty) RetroStrings.extensionVersion(e.version),
    if (e.update case final update?)
      update.permissions.isEmpty
          ? RetroStrings.extensionUpdateReady(update.version)
          : RetroStrings.extensionUpdateAsks(update.version, update.permissions.join(', ')),
    if (e.id == BrowserExtensions.protonVpnId) RetroStrings.protonVpnHint,
  ].join('\n');

  Future<void> _addFile() async {
    final picked = await FilePickerService.instance.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['crx', 'zip'],
      withData: true,
    );
    final file = picked?.files.single;
    if (file == null) return;
    final bytes = file.bytes ?? (file.path != null ? await File(file.path!).readAsBytes() : null);
    if (bytes == null) return;
    final dot = file.name.lastIndexOf('.');
    _report(await _extensions.addPackage(bytes, dot > 0 ? file.name.substring(0, dot) : file.name));
  }

  Future<void> _addFolder() async {
    final dir = await FilePickerService.instance.getDirectoryPath(dialogTitle: RetroStrings.addExtensionFolder);
    if (dir == null) return;
    _report(await _extensions.addFolder(dir));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _extensions,
      builder: (context, _) {
        final items = _extensions.items;
        Widget? addButton(String id, String label, Future<String?> Function() add) {
          if (items.any((e) => e.id == id)) return null;
          return FilledButton(
            onPressed: _extensions.installing != null ? null : () async => _report(await add()),
            child: Text(_extensions.installing == id ? RetroStrings.extensionInstalling : label),
          );
        }

        return _Card(
          children: [
            ListTile(title: Text(RetroStrings.extensions), subtitle: Text(RetroStrings.extensionsHint)),
            // The engine's built-in extensions (nothing to open) stay out.
            for (final e in items.where((e) => e.openUrl != null)) ...[
              ListTile(
                leading: const BrowserIcon(Symbols.extension_rounded, size: 20),
                title: Text(e.name),
                subtitle: Text(_about(e)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (e.openUrl != null)
                      TextButton(
                        onPressed: e.enabled
                            ? () => unawaited(BrowserController.instance.newTab(url: e.openUrl))
                            : null,
                        child: Text(RetroStrings.open),
                      ),
                    Switch(value: e.enabled, onChanged: (v) => unawaited(_extensions.setEnabled(e.id, v))),
                    IconButton(
                      tooltip: RetroStrings.removeExtension,
                      icon: const BrowserIcon(Symbols.delete_rounded, size: 18),
                      onPressed: () => unawaited(_extensions.remove(e.id)),
                    ),
                  ],
                ),
              ),
              if (e.update != null)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(start: 56, bottom: 4),
                    child: OutlinedButton(
                      onPressed: () async {
                        final error = await _extensions.installUpdate(e.id);
                        if (error != null) widget.onMessage('${RetroStrings.extensionFailed}: $error');
                      },
                      child: Text(RetroStrings.extensionUpdateNow),
                    ),
                  ),
                ),
              SwitchListTile(
                dense: true,
                contentPadding: const EdgeInsetsDirectional.only(start: 56, end: 16),
                title: Text(RetroStrings.extensionInPrivate),
                subtitle: Text(RetroStrings.extensionInPrivateHint),
                value: e.inPrivate,
                onChanged: e.enabled ? (v) => unawaited(_extensions.setInPrivate(e.id, v)) : null,
              ),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ?addButton(BrowserExtensions.protonPassId, RetroStrings.addProtonPass, _extensions.addProtonPass),
                  ?addButton(BrowserExtensions.protonVpnId, RetroStrings.addProtonVpn, _extensions.addProtonVpn),
                  OutlinedButton(onPressed: () => unawaited(_addFile()), child: Text(RetroStrings.addExtensionFile)),
                  OutlinedButton(
                    onPressed: () => unawaited(_addFolder()),
                    child: Text(RetroStrings.addExtensionFolder),
                  ),
                  if (items.any((e) => e.openUrl != null))
                    OutlinedButton(
                      onPressed: _extensions.checking ? null : () => unawaited(_checkUpdates()),
                      child: Text(
                        _extensions.checking ? RetroStrings.extensionUpdateChecking : RetroStrings.extensionUpdateCheck,
                      ),
                    ),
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

/// A 50 to 150 % slider that applies when released.
class BrowserSliderTile extends StatefulWidget {
  const BrowserSliderTile({super.key, required this.label, required this.value, required this.onChanged});

  final String label;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  State<BrowserSliderTile> createState() => BrowserSliderTileState();
}

class BrowserSliderTileState extends State<BrowserSliderTile> {
  late double _value = widget.value.toDouble();

  @override
  void didUpdateWidget(BrowserSliderTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _value = widget.value.toDouble();
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(widget.label),
      subtitle: Slider(
        value: _value.clamp(50, 150),
        min: 50,
        max: 150,
        divisions: 20,
        label: '${_value.round()} %',
        onChanged: (v) => setState(() => _value = v),
        onChangeEnd: (v) => widget.onChanged(v.round()),
      ),
      trailing: SizedBox(width: 48, child: Text('${_value.round()} %', textAlign: TextAlign.end)),
    );
  }
}
