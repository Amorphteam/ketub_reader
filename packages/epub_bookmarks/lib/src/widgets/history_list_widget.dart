import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../cubit/bookmark_cubit.dart';
import '../models/bookmark_models.dart';

const double _tocBaseFontSize = 16.0;

class HistoryListWidget extends StatelessWidget {
  const HistoryListWidget({
    super.key,
    required this.historyList,
    this.groupResultsByBookName = true,
    this.itemUseCard = false,
    this.showItemPageNumber = true,
    this.itemCardColor,
    required this.onHistoryTap,
    required this.onRefresh,
  });

  final List<History> historyList;
  final bool groupResultsByBookName;
  final bool itemUseCard;
  final bool showItemPageNumber;
  final Color? itemCardColor;
  final Future<void> Function(BuildContext context, History history) onHistoryTap;
  final VoidCallback onRefresh;

  int _pageDisplay(History history) {
    final double doubleValue = double.parse(history.pageIndex);
    return doubleValue.toInt();
  }

  Widget _buildRow(BuildContext context, History history) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final int intValue = _pageDisplay(history);

    // RTL Row: first = right (bullet + title), last = left (delete).
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        onHistoryTap(context, history);
        onRefresh();
      },
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8.0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 7, end: 8),
                    child: Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      history.title,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontSize: _tocBaseFontSize,
                        color: scheme.onSurface,
                      ),
                      textAlign: TextAlign.right,
                    ),
                  ),
                ],
              ),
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
            onTap: () {
              context.read<BookmarkCubit>().deleteHistory(history.id!);
            },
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

  Widget _wrapItem(
    BuildContext context,
    Widget row, {
    required bool showDividerAfter,
  }) {
    if (itemUseCard) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Card(
          elevation: 0,
          shadowColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          color: itemCardColor,
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: row,
          ),
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: row,
        ),
        if (showDividerAfter) const Divider(height: 0.5),
      ],
    );
  }

  /// Phone stays one column. Tablet portrait uses 2, landscape uses 3.
  int _columnCount(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    if (size.shortestSide < 600) return 1;
    return size.width > size.height ? 3 : 2;
  }

  List<Widget> _columnRows(BuildContext context, List<Widget> tiles) {
    final columns = _columnCount(context);
    if (columns == 1) return tiles;
    final rows = <Widget>[];
    for (var i = 0; i < tiles.length; i += columns) {
      rows.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var c = 0; c < columns; c++)
              Expanded(
                child: i + c < tiles.length
                    ? tiles[i + c]
                    : const SizedBox.shrink(),
              ),
          ],
        ),
      );
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    if (!groupResultsByBookName) {
      final tiles = <Widget>[
        for (var index = 0; index < historyList.length; index++)
          _wrapItem(
            context,
            _buildRow(context, historyList[index]),
            showDividerAfter: !itemUseCard && index != historyList.length - 1,
          ),
      ];
      return ListView(
        padding: const EdgeInsets.only(top: 16.0, right: 8.0, left: 8.0),
        children: _columnRows(context, tiles),
      );
    }

    final Map<String, List<History>> groupedHistory = {};
    for (final history in historyList) {
      groupedHistory.putIfAbsent(history.bookName, () => []).add(history);
    }

    return ListView.builder(
      padding: const EdgeInsets.only(top: 16.0, right: 8.0, left: 8.0),
      itemCount: groupedHistory.length,
      itemBuilder: (context, bookIndex) {
        final bookName = groupedHistory.keys.elementAt(bookIndex);
        final bookHistory = groupedHistory[bookName]!;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Card(
              child: SizedBox(
                width: double.infinity,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8),
                  child: Text(
                    textAlign: TextAlign.right,
                    bookName,
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
              ),
            ),
            ..._columnRows(context, [
              for (var i = 0; i < bookHistory.length; i++)
                _wrapItem(
                  context,
                  _buildRow(context, bookHistory[i]),
                  showDividerAfter: !itemUseCard && i != bookHistory.length - 1,
                ),
            ]),
          ],
        );
      },
    );
  }
}
