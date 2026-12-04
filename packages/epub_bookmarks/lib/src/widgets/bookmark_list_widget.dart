import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../cubit/bookmark_cubit.dart';
import '../models/bookmark_models.dart';

const double _tocBaseFontSize = 16.0;

class BookmarkListWidget extends StatelessWidget {
  const BookmarkListWidget({
    super.key,
    required this.bookmarkList,
    this.groupResultsByBookName = true,
    this.itemUseCard = false,
    this.showItemPageNumber = true,
    this.itemCardColor,
    required this.onBookmarkTap,
    required this.onRefresh,
  });

  final List<Bookmark> bookmarkList;
  final bool groupResultsByBookName;
  /// When true, each row is a flat [Card] instead of a plain row + [Divider].
  final bool itemUseCard;
  /// When false, the page index is not shown on the right.
  final bool showItemPageNumber;
  /// Background for each item [Card] when [itemUseCard] is true.
  final Color? itemCardColor;
  final Future<void> Function(BuildContext context, Bookmark bookmark) onBookmarkTap;
  final VoidCallback onRefresh;

  int _pageDisplay(Bookmark bookmark) {
    final double doubleValue = double.parse(bookmark.pageIndex);
    return doubleValue.toInt();
  }

  Widget _buildRow(BuildContext context, Bookmark bookmark) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final int intValue = _pageDisplay(bookmark);

    // RTL Row: first = right (bullet + title), last = left (delete).
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        onBookmarkTap(context, bookmark);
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
                      bookmark.title,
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
              context.read<BookmarkCubit>().deleteBookmark(bookmark.id!);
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
        for (var index = 0; index < bookmarkList.length; index++)
          _wrapItem(
            context,
            _buildRow(context, bookmarkList[index]),
            showDividerAfter: !itemUseCard && index != bookmarkList.length - 1,
          ),
      ];
      return ListView(
        padding: const EdgeInsets.only(top: 16.0, right: 8.0, left: 8.0),
        children: _columnRows(context, tiles),
      );
    }

    final Map<String, List<Bookmark>> groupedBookmarks = {};
    for (final bookmark in bookmarkList) {
      groupedBookmarks.putIfAbsent(bookmark.bookName, () => []).add(bookmark);
    }

    return ListView.builder(
      padding: const EdgeInsets.only(top: 16.0, right: 8.0, left: 8.0),
      itemCount: groupedBookmarks.length,
      itemBuilder: (context, bookIndex) {
        final bookName = groupedBookmarks.keys.elementAt(bookIndex);
        final bookBookmarks = groupedBookmarks[bookName]!;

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
              for (var i = 0; i < bookBookmarks.length; i++)
                _wrapItem(
                  context,
                  _buildRow(context, bookBookmarks[i]),
                  showDividerAfter:
                      !itemUseCard && i != bookBookmarks.length - 1,
                ),
            ]),
          ],
        );
      },
    );
  }
}
