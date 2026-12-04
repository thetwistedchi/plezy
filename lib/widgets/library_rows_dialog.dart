import 'package:flutter/material.dart';

import '../i18n/retro_strings.dart';
import '../media/media_hub.dart';
import '../services/retrowave/library_row_filter.dart';

/// Fork: one switch per kind of row of a library type ([all]: the rows now
/// shown; rows switched off before are listed too).
Future<void> showLibraryRowsDialog(BuildContext context, String type, List<MediaHub> all) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialog) {
          // One switch per kind of row: the rows now shown, then hidden ones.
          final seen = <String>{};
          final shown = [
            for (final hub in all)
              if (seen.add(LibraryRowFilter.rowOf(hub))) hub,
          ];
          final hiddenOnly = {
            for (final e in LibraryRowFilter.hiddenOf(type).entries)
              if (!seen.contains(e.key)) e.key: e.value,
          };
          return AlertDialog(
            title: Text(RetroStrings.libraryRows),
            content: SizedBox(
              width: 460,
              child: ListView(
                shrinkWrap: true,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(RetroStrings.libraryRowsHint),
                  ),
                  for (final hub in shown)
                    SwitchListTile(
                      title: Text(hub.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      value: !LibraryRowFilter.isHidden(type, hub),
                      onChanged: (on) async {
                        await LibraryRowFilter.setHidden(type, hub, !on);
                        setDialog(() {});
                      },
                    ),
                  for (final e in hiddenOnly.entries)
                    SwitchListTile(
                      title: Text(e.value.isEmpty ? e.key : e.value, maxLines: 1, overflow: TextOverflow.ellipsis),
                      value: false,
                      onChanged: (on) async {
                        await LibraryRowFilter.unhide(type, e.key);
                        setDialog(() {});
                      },
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text(RetroStrings.close)),
            ],
          );
        },
      ),
    );
  }
