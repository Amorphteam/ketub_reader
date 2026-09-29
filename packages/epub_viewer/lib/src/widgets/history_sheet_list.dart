import 'package:flutter/material.dart';

import '../models/epub_viewer_persistence.dart';

const double _historyTitleFontSize = 16.0;

/// History list for the in-reader bottom sheet.
///
/// Layout (RTL): bullet + title on the right, delete chip on the left.
/// Card fill uses [ColorScheme.primaryContainer] — same theme token as
/// bookmark / home cards (no hardcoded colors).
class HistorySheetList extends StatelessWidget {
  const HistorySheetList({
    super.key,
    required this.historyList,
    required this.scrollController,
    this.showItemPageNumber = false,
    required this.onHistoryTap,
    required this.onDelete,
  });

  final List<EpubHistoryEntry> historyList;
  final ScrollController scrollController;
  final bool showItemPageNumber;
  final Future<void> Function(EpubHistoryEntry history) onHistoryTap;
  final Future<void> Function(EpubHistoryEntry history) onDelete;

  int _pageDisplay(EpubHistoryEntry history) {
    final double doubleValue = double.tryParse(history.pageIndex) ?? 0;
    return doubleValue.toInt();
  }

  /// Strip HTML breaks / newlines so titles stay on one line.
  String _cleanTitle(String title) {
    return title
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
        .replaceAll('\n', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  Widget _buildRow(BuildContext context, EpubHistoryEntry history) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final int intValue = _pageDisplay(history);
    final title = _cleanTitle(history.title);

    // RTL Row: first child = right, last child = left → text+bullet right, delete left.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onHistoryTap(history),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsetsDirectional.only(top: 7, end: 8),
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: scheme.primary,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontSize: _historyTitleFontSize,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
                if (history.bookName.trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    history.bookName.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (showItemPageNumber) ...[
            const SizedBox(width: 8),
            Text(
              (intValue + 1).toString(),
              style: theme.textTheme.titleSmall,
            ),
          ],
          const SizedBox(width: 12),
          GestureDetector(
            onTap: () => onDelete(history),
            child: CircleAvatar(
              radius: 12,
              backgroundColor: scheme.primary,
              child: Icon(
                Icons.close_rounded,
                size: 16,
                color: scheme.onPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    if (historyList.isEmpty) {
      return Center(
        child: Text(
          'لا يوجد سجل قراءة',
          style: Theme.of(context).textTheme.titleMedium,
        ),
      );
    }

    return ListView.builder(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      itemCount: historyList.length,
      itemBuilder: (context, index) {
        final history = historyList[index];
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Card(
            elevation: 0,
            shadowColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            color: scheme.primaryContainer,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              child: _buildRow(context, history),
            ),
          ),
        );
      },
    );
  }
}
