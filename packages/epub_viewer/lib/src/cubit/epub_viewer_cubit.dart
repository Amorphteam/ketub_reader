import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart';
import 'package:epub_parser/epub_parser.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:shared_preferences/shared_preferences.dart';
import '../helper/style_helper.dart';
import '../models/epub_viewer_persistence.dart';
import '../models/search_model.dart';
import '../models/style_model.dart';
import '../utils/arabic_text_helper.dart';
import '../utils/epub_content_helper.dart';
part 'epub_viewer_cubit.freezed.dart';
part 'epub_viewer_state.dart';

/// Helper class to store information about a block tag
class _BlockTagInfo {
  final String blockTag;
  final int startIndex;
  final int endIndex;
  
  const _BlockTagInfo(this.blockTag, this.startIndex, this.endIndex);
}

class EpubViewerCubit extends Cubit<EpubViewerState> {
  EpubViewerCubit({required this.persistence}) : super(const EpubViewerState.initial());
  
  final EpubViewerPersistence persistence;

  int _layoutSequenceTick = 0;

  void _emitPageChanged(int? pageNumber) {
    emit(EpubViewerState.pageChanged(
      pageNumber: pageNumber,
      layoutSequence: ++_layoutSequenceTick,
    ));
  }
  
  EpubBook? _epubBook;
  List<String>? _spineHtmlContent;
  List<String>? _spineHtmlFileName;
  List<int>? _spineHtmlFileIndex;
  List<HtmlFileInfo>? _epubContent;

  String? _assetPath;
  String? _bookTitle;
  List<EpubChapter>? _tocTreeList;
  StyleHelper styleHelper = StyleHelper();
  
  // Track current page for slider
  int _currentPage = 0;
  int _bookmarkEpoch = 0;
  final Set<String> _bookmarkedPages = {};
  Timer? _bookmarkCheckTimer;

  /// Whether the page currently on screen is saved. Survives style and page
  /// states that are not themselves bookmark states.
  bool get isCurrentPageBookmarked =>
      _bookmarkedPages.contains(_currentPage.toString());
  
  // UI State
  bool _isSliderVisible = true;
  bool _isSearchOpen = false;
  bool _isAboutUsBook = false;
  int _currentSearchIndex = 0;
  String _currentSearchTerm = '';
  
  // Content caching (persistent content)
  List<String> _cachedContent = [];
  String _cachedBookTitle = '';
  FontSizeCustom _cachedFontSize = FontSizeCustom.medium;
  LineHeightCustom _cachedLineHeight = LineHeightCustom.medium;
  FontFamily _cachedFontFamily = FontFamily.font1;
  Color _cachedBackgroundColor = const Color(0xFFFFFFFF);
  bool _cachedUseCustomBackgroundColor = false;
  bool _cachedUseUniformTextColor = false;
  Color _cachedUniformTextColor = const Color(0xFF000000);
  bool _cachedHideArabicDiacritics = false;
  
  // Search state
  List<String> _originalContent = []; // Store original content before highlighting
  List<SearchModel> _currentSearchResults = [];
  Map<int, List<String>> _pageHighlights = {}; // Map of page index to list of highlight IDs
  Map<int, int> _highlightIndexPerPage = {}; // Map of page index to current highlight index on that page
  /// Set after a full [highlightContent] pass; used to skip rebuilding all spine HTML on next/prev page jumps.
  String _lastSearchHighlightNormalizedTerm = '';

  /// After search navigation / [emit(loaded)] refresh, the spine list can briefly still
  /// report the previous item as visible; ignore scroll-driven page updates so
  /// [_currentPage] stays aligned with the active search result.
  DateTime? _suppressScrollPageSyncUntil;
  
  // Debounce timer for iOS slider
  Timer? _iosSliderDebounceTimer;
  
  // History saving timer (debounced to avoid saving too frequently)
  Timer? _historySaveTimer;

  // Getters for UI state
  bool get isSliderVisible => _isSliderVisible;
  bool get isSearchOpen => _isSearchOpen;
  bool get isAboutUsBook => _isAboutUsBook;
  int get currentSearchIndex => _currentSearchIndex;
  List<String> get cachedContent => _cachedContent;
  String get cachedBookTitle => _cachedBookTitle;
  FontSizeCustom get cachedFontSize => _cachedFontSize;
  LineHeightCustom get cachedLineHeight => _cachedLineHeight;
  FontFamily get cachedFontFamily => _cachedFontFamily;
  Color get cachedBackgroundColor => _cachedBackgroundColor;
  bool get useCustomBackgroundColor => _cachedUseCustomBackgroundColor;
  bool get useUniformTextColor => _cachedUseUniformTextColor;
  Color get cachedUniformTextColor => _cachedUniformTextColor;
  bool get hideArabicDiacritics => _cachedHideArabicDiacritics;
  
  // Getters for book and TOC
  String? get currentBookPath => _assetPath;
  int get currentPage => _currentPage;
  List<EpubChapter>? get tocTreeList => _tocTreeList;
  String? get currentSectionName => _getCurrentSectionName();
  String? get currentSectionFileName => _getCurrentSectionFileName();
  
  // Getters for search
  List<SearchModel> get currentSearchResults => _currentSearchResults;
  Map<int, List<String>> get pageHighlights => _pageHighlights;
  int getHighlightIndexForPage(int pageIndex) => _highlightIndexPerPage[pageIndex] ?? 0;

  /// Spine index for the active search hit (from [_currentSearchIndex]), not from
  /// scroll-reported [_currentPage] which can lag after [emit(loaded)].
  int _resolvedSpineIndexForActiveSearchHit() {
    final n = _cachedContent.length;
    if (n == 0) return 0;
    final maxIndex = n - 1;
    if (_currentSearchTerm.isEmpty || _currentSearchResults.isEmpty) {
      return _currentPage.clamp(0, maxIndex);
    }
    final i = _currentSearchIndex.clamp(0, _currentSearchResults.length - 1);
    return (_currentSearchResults[i].pageIndex - 1).clamp(0, maxIndex);
  }

  void _alignSpinePageToCurrentSearchResult(List<SearchModel> searchResults) {
    if (searchResults.isEmpty || _cachedContent.isEmpty) return;
    final i = _currentSearchIndex.clamp(0, searchResults.length - 1);
    final spine = searchResults[i].pageIndex - 1;
    final maxIndex = _cachedContent.length - 1;
    if (spine >= 0 && spine <= maxIndex) {
      _currentPage = spine;
    }
  }

  String? getCurrentHighlightId() {
    final spine = _resolvedSpineIndexForActiveSearchHit();
    final highlights = _pageHighlights[spine];
    if (highlights == null || highlights.isEmpty) return null;
    final highlightIndex = _highlightIndexPerPage[spine] ?? 0;
    if (highlightIndex >= 0 && highlightIndex < highlights.length) {
      return highlights[highlightIndex];
    }
    return highlights.first;
  }

  /// Strip [data-epub-active-search] from HTML (all pages) before re-applying.
  static String _stripActiveSearchMarker(String html) {
    return html.replaceAll(
      RegExp(r'\sdata-epub-active-search="1"', caseSensitive: false),
      '',
    );
  }

  /// Put `data-epub-active-search="1"` on the **first** opening tag that has [highlightDomId].
  static String _injectActiveSearchMarker(String html, String highlightDomId) {
    if (highlightDomId.isEmpty) return html;
    final re = RegExp(
      r'(<\w+[^>]*\bid="' + RegExp.escape(highlightDomId) + r'"[^>]*)(>)',
      caseSensitive: false,
    );
    final m = re.firstMatch(html);
    if (m == null) return html;
    final full = m.group(0)!;
    if (full.toLowerCase().contains('data-epub-active-search')) return html;
    return html.replaceFirst(full, '${m.group(1)} data-epub-active-search="1"${m.group(2)}');
  }

  /// Highlights the **paragraph/block** that owns the current hit (`id="highlight_n"`).
  void _applyActiveSearchVisualInPlace(List<String> pages) {
    if (_currentSearchTerm.isEmpty || pages.isEmpty) return;
    final activeId = getCurrentHighlightId();
    for (var i = 0; i < pages.length; i++) {
      pages[i] = _stripActiveSearchMarker(pages[i]);
    }
    if (activeId != null) {
      final pg = _resolvedSpineIndexForActiveSearchHit().clamp(0, pages.length - 1);
      pages[pg] = _injectActiveSearchMarker(pages[pg], activeId);
    }
  }

  void _emitSearchVisualRefresh() {
    _currentPage = _resolvedSpineIndexForActiveSearchHit();
    _applyActiveSearchVisualInPlace(_cachedContent);
    // New outer list for Bloc/UI cache invalidation, and assign it to
    // `_cachedContent` so the next in-place marker pass mutates the same list
    // the UI last received. Otherwise `emit(List.from(_cachedContent))` leaves
    // state holding a different list whose string slots never get updated.
    _cachedContent = List<String>.from(_cachedContent);
    emit(EpubViewerState.loaded(
      content: _cachedContent,
      epubTitle: _cachedBookTitle,
      tocTreeList: _tocTreeList,
    ));
    _suppressScrollPageSyncUntil =
        DateTime.now().add(const Duration(milliseconds: 450));
  }

  void _invalidateBookmarkChecks() {
    _bookmarkEpoch++;
    _bookmarkCheckTimer?.cancel();
  }

  void _rememberBookmark(String pageIndex, bool marked) {
    if (marked) {
      _bookmarkedPages.add(pageIndex);
    } else {
      _bookmarkedPages.remove(pageIndex);
    }
  }

  void _scheduleBookmarkCheck(
    String bookPath, {
    Duration delay = const Duration(milliseconds: 200),
  }) {
    _bookmarkCheckTimer?.cancel();
    final epoch = _bookmarkEpoch;
    _bookmarkCheckTimer = Timer(delay, () {
      if (epoch != _bookmarkEpoch) return;
      checkBookmark(bookPath, _currentPage.toString());
    });
  }

  Future<void> checkBookmark(String bookPath, String pageIndex) async {
    final epoch = _bookmarkEpoch;
    try {
      final bool isBookmarked =
          await persistence.bookmarkDataSource.isBookmarked(bookPath, pageIndex);
      if (epoch != _bookmarkEpoch || pageIndex != _currentPage.toString()) {
        return;
      }
      _rememberBookmark(pageIndex, isBookmarked);
      emit(isBookmarked
          ? const EpubViewerState.bookmarkPresent()
          : const EpubViewerState.bookmarkAbsent());
    } catch (e, st) {
      debugPrint('checkBookmark failed: $e\n$st');
      if (epoch != _bookmarkEpoch || pageIndex != _currentPage.toString()) {
        return;
      }
      _rememberBookmark(pageIndex, false);
      emit(const EpubViewerState.bookmarkAbsent());
    }
  }

  /// Toggle bookmark for the page on screen. Later page-scroll checks cannot
  /// overwrite this result.
  Future<void> toggleBookmark() async {
    if (_assetPath == null || _spineHtmlContent == null) return;

    _invalidateBookmarkChecks();
    final epoch = _bookmarkEpoch;
    final String bookPath = _assetPath!.replaceFirst('assets/epub/', '');
    final String pageIndex = _currentPage.toString();

    final bool isBookmarked =
        await persistence.bookmarkDataSource.isBookmarked(bookPath, pageIndex);
    if (epoch != _bookmarkEpoch) return;

    if (isBookmarked) {
      await persistence.bookmarkDataSource.removeBookmark(bookPath, pageIndex);
      if (epoch != _bookmarkEpoch) return;
      _rememberBookmark(pageIndex, false);
      emit(const EpubViewerState.bookmarkAbsent());
      return;
    }

    final String? headingTitle = findPreviousHeading(_currentPage);
    final String bookmarkTitle =
        headingTitle ?? 'علامة مرجعية على كتاب $_cachedBookTitle';
    final saved = await persistence.bookmarkDataSource.saveBookmark(
      EpubBookmark(
        title: bookmarkTitle,
        bookName: _cachedBookTitle,
        bookPath: bookPath,
        pageIndex: pageIndex,
        fileName: _getCurrentSectionFileName(),
      ),
    );
    if (epoch != _bookmarkEpoch) return;
    final nowMarked = saved ||
        await persistence.bookmarkDataSource.isBookmarked(bookPath, pageIndex);
    if (epoch != _bookmarkEpoch) return;
    _rememberBookmark(pageIndex, nowMarked);
    emit(EpubViewerState.bookmarkAdded(status: nowMarked ? 1 : -1));
    if (nowMarked) {
      emit(const EpubViewerState.bookmarkPresent());
    }
  }

  /// Find the previous heading from current page
  String? findPreviousHeading(int currentPage) {
    if (_spineHtmlContent == null || _spineHtmlContent!.isEmpty) return null;
    
    String? headingText;
    final int contentIndex = currentPage;

    // Traverse the pages backward from the current page to find the first heading
    for (int i = contentIndex; i >= 0 && i < _spineHtmlContent!.length; i--) {
      final dom.Document document = html_parser.parse(_spineHtmlContent![i]);
      final List<dom.Element> headings = document.querySelectorAll('h1, h2, h3, h4, h5, h6');

      if (headings.isNotEmpty) {
        // Check if the heading has a title attribute
        final dom.Element lastHeading = headings.last;
        final String? title = lastHeading.attributes['title'];

        if (title != null) {
          headingText = title.trim();
        } else {
          headingText = lastHeading.text.trim();
        }
        break;
      }
    }

    return headingText;
  }

  String? _getCurrentSectionName() {
    final fileNames = _spineHtmlFileName;
    final chapters = _tocTreeList;
    if (fileNames == null ||
        chapters == null ||
        fileNames.isEmpty ||
        chapters.isEmpty ||
        _currentPage < 0 ||
        _currentPage >= fileNames.length) {
      return null;
    }

    final currentFileName = fileNames[_currentPage];
    final currentBaseName = currentFileName.split('/').last;
    final matched = _findChapterByFileName(chapters, currentFileName, currentBaseName);
    return matched?.Title?.trim();
  }

  String? _getCurrentSectionFileName() {
    final fileNames = _spineHtmlFileName;
    if (fileNames == null ||
        fileNames.isEmpty ||
        _currentPage < 0 ||
        _currentPage >= fileNames.length) {
      return null;
    }
    return fileNames[_currentPage];
  }

  EpubChapter? _findChapterByFileName(
    List<EpubChapter> chapters,
    String fullFileName,
    String baseFileName,
  ) {
    for (final chapter in chapters) {
      final chapterFile = chapter.ContentFileName;
      if (chapterFile != null && chapterFile.isNotEmpty) {
        final chapterBase = chapterFile.split('/').last;
        if (chapterFile == fullFileName ||
            chapterFile == baseFileName ||
            chapterBase == baseFileName) {
          return chapter;
        }
      }

      final sub = chapter.SubChapters;
      if (sub != null && sub.isNotEmpty) {
        final subMatch = _findChapterByFileName(sub, fullFileName, baseFileName);
        if (subMatch != null) return subMatch;
      }
    }
    return null;
  }

  Future<void> removeBookmark(String bookPath, String pageNumber) async {
    try {
      await persistence.bookmarkDataSource.removeBookmark(bookPath, pageNumber);
      emit(const EpubViewerState.bookmarkAbsent());
    } catch (error) {
      emit(EpubViewerState.error(error: error.toString()));
    }
  }


  Future<void> loadAndParseEpub(String assetPath) async {
    emit(const EpubViewerState.loading());

    try {
      final EpubBook epubBook = await loadEpubFromAsset(assetPath);
      final List<HtmlFileInfo> epubContent =
      await extractHtmlContentWithEmbeddedImages(epubBook);
      final spineItems = epubBook.Schema?.Package?.Spine?.Items;
      final List<String> idRefs = [];

      if (spineItems != null) {
        for (final item in spineItems) {
          if (item.IdRef != null) {
            idRefs.add(item.IdRef!);
          }
        }
      }

      _storeEpubDetails(epubBook, reorderHtmlFilesBasedOnSpine(epubContent, idRefs), assetPath);
      
      // Cache content
      _cachedContent = _spineHtmlContent ?? [];
      _cachedBookTitle = _bookTitle ?? '';
      
      // Check if it's About Us book
      if (assetPath.contains('0.epub')) {
        _isAboutUsBook = true;
      }

      // Jump to bookmark / history / search page / TOC / deep link *before* emitting
      // `loaded`, so the first paint already has the correct `currentPage` and listeners
      // (e.g. external search highlight) do not need arbitrary delays.
      await handlePostLoadNavigation();

      emit(EpubViewerState.loaded(
        content: _spineHtmlContent!,
        epubTitle: _bookTitle ?? '',
        tocTreeList: _tocTreeList,
      ),);
      
      // Check bookmark after loading if we have a book path
      if (_assetPath != null && _currentPage >= 0) {
        final String bookPath = _assetPath!.replaceFirst('assets/epub/', '');
        await checkBookmark(bookPath, _currentPage.toString());
      }
    } catch (error) {
      emit(EpubViewerState.error(error: error.toString()));
    }
  }


  Future<void> emitLastPageSeen() async {
    if (_assetPath == null) return;
    final cleanPath = _assetPath!.replaceFirst('assets/epub/', '');
    final lastPageNumber = await persistence.pageProgressStore.loadLastPage(cleanPath);
    if (lastPageNumber != null) {
      jumpToPage(newPage: lastPageNumber.toInt());
    }
  }

  Future<void> emitCustomPageSeen(String customPage) async {
    jumpToPage(newPage: int.parse(customPage));
  }

  void _storeEpubDetails(EpubBook epubBook, List<HtmlFileInfo> epubContent,
      String assetPath,) {
    _epubBook = epubBook;
    _epubContent = epubContent;
    _spineHtmlContent =
        epubContent.map((info) => info.modifiedHtmlContent).toList();
    _spineHtmlFileName = epubContent.map((info) => info.fileName).toList();
    _spineHtmlFileIndex = epubContent.map((info) => info.pageIndex).toList();
    _assetPath = assetPath;
    _bookTitle = epubBook.Title;
    _tocTreeList = epubBook.Chapters;

  }

  void changeStyle({
    FontSizeCustom? fontSize,
    LineHeightCustom? lineSpace,
    FontFamily? fontFamily,
    Color? backgroundColor,
    bool? useCustomBackgroundColor,
    bool? useUniformTextColor,
    Color? uniformTextColor,
    bool? hideArabicDiacritics,
  }) {
    if (fontSize != null) {
      styleHelper.changeFontSize(fontSize);
      _cachedFontSize = fontSize;
    }
    if (lineSpace != null) {
      styleHelper.changeLineSpace(lineSpace);
      _cachedLineHeight = lineSpace;
    }
    if (fontFamily != null) {
      styleHelper.changeFontFamily(fontFamily);
      _cachedFontFamily = fontFamily;
    }
    if (backgroundColor != null) {
      styleHelper.changeBackgroundColor(backgroundColor);
      _cachedBackgroundColor = backgroundColor;
    }
    if (useCustomBackgroundColor != null) {
      styleHelper.toggleCustomBackgroundColor(useCustomBackgroundColor);
      _cachedUseCustomBackgroundColor = useCustomBackgroundColor;
    }
    if (useUniformTextColor != null) {
      styleHelper.toggleUniformTextColor(useUniformTextColor);
      _cachedUseUniformTextColor = useUniformTextColor;
    }
    if (uniformTextColor != null) {
      styleHelper.changeUniformTextColor(uniformTextColor);
      _cachedUniformTextColor = uniformTextColor;
    }
    if (hideArabicDiacritics != null) {
      styleHelper.toggleHideArabicDiacritics(hideArabicDiacritics);
      _cachedHideArabicDiacritics = hideArabicDiacritics;
    }

    styleHelper.saveToPrefs();

    emit(EpubViewerState.styleChanged(
      fontSize: fontSize,
      lineHeight: lineSpace,
      fontFamily: fontFamily,
      backgroundColor: backgroundColor,
      useCustomBackgroundColor: useCustomBackgroundColor,
      useUniformTextColor: useUniformTextColor,
      uniformTextColor: uniformTextColor,
      hideArabicDiacritics: hideArabicDiacritics,
    ));
  }


  Future<void> jumpToPage({
    String? chapterFileName,
    int? newPage,
    bool tryChapterTextPrefixFallback = false,
  }) async {
    if (newPage != null) {
      _currentPage = newPage;
      _emitPageChanged(newPage);
      
      // Check bookmark after page change
      if (_assetPath != null) {
        final String bookPath = _assetPath!.replaceFirst('assets/epub/', '');
        _scheduleBookmarkCheck(bookPath);
      }
    }
    if (chapterFileName != null) {
      try {
        final int spineNumber =
        await findPageIndexInEpub(_epubBook!, chapterFileName, useSpineOrder: true);
        _currentPage = spineNumber;
        _emitPageChanged(spineNumber);
      } catch (error) {
        if (tryChapterTextPrefixFallback &&
            !chapterFileName.contains('/') &&
            _epubBook != null) {
          try {
            final int spineNumber = await findPageIndexInEpub(
              _epubBook!,
              'Text/$chapterFileName',
              useSpineOrder: true,
            );
            _currentPage = spineNumber;
            _emitPageChanged(spineNumber);
            return;
          } catch (_) {
            // fall through to emit original error
          }
        }
        emit(EpubViewerState.error(error: error.toString()));
      }
    }
  }

  /// Jump to page when slider is released (Android) or after debounce (iOS)
  void jumpToPageFromSlider(double page) {
    final int targetPage = page.toInt();
    if (targetPage != _currentPage) {
      _currentPage = targetPage;
      _emitPageChanged(_currentPage);
    }
  }

  /// Update current page from scroll position (debounced)
  void updateCurrentPageFromScroll(int pageIndex) {
    final until = _suppressScrollPageSyncUntil;
    if (until != null && DateTime.now().isBefore(until)) {
      return;
    }
    if (pageIndex != _currentPage) {
      _currentPage = pageIndex;
      _emitPageChanged(_currentPage);
      
      if (_assetPath != null) {
        final String bookPath = _assetPath!.replaceFirst('assets/epub/', '');
        _scheduleBookmarkCheck(bookPath);
      }
      
      // Debounce history saving (save after user stops scrolling for a bit)
      _historySaveTimer?.cancel();
      _historySaveTimer = Timer(const Duration(seconds: 2), () {
        saveCurrentHistory();
      });
    }
  }

  /// Toggle search bar visibility
  void toggleSearch(bool open) {
    _isSearchOpen = open;
    
    if (!open) {
      _suppressScrollPageSyncUntil = null;
      // Restore original content when search is closed
      if (_originalContent.isNotEmpty) {
        _cachedContent = List<String>.from(_originalContent);
        _originalContent = [];
        _pageHighlights = {};
        _highlightIndexPerPage = {};
        _lastSearchHighlightNormalizedTerm = '';
        // Emit loaded state with original content
        emit(EpubViewerState.loaded(
          content: _cachedContent,
          epubTitle: _cachedBookTitle,
          tocTreeList: _tocTreeList,
        ));
      } else {
        // Emit current state to trigger UI rebuild
        _emitCurrentStateForUIUpdate();
      }
    } else {
      // Emit current state to trigger UI rebuild when opening search
      _emitCurrentStateForUIUpdate();
    }
  }
  
  /// Emit current state to trigger UI rebuild (for UI-only changes like search toggle)
  void _emitCurrentStateForUIUpdate() {
    // Re-emit the current state to trigger a rebuild
    if (_cachedContent.isNotEmpty) {
      _cachedContent = List<String>.from(_cachedContent);
      emit(EpubViewerState.loaded(
        content: _cachedContent,
        epubTitle: _cachedBookTitle,
        tocTreeList: _tocTreeList,
      ));
    } else {
      // If no content, emit pageChanged to trigger rebuild
      _emitPageChanged(_currentPage);
    }
  }

  /// Show or hide the reading chrome (app bar + bottom slider).
  void toggleSlider(bool visible) {
    _isSliderVisible = visible;
  }

  /// Flip app bar / bottom bar visibility.
  void toggleReadingChrome() {
    _isSliderVisible = !_isSliderVisible;
  }

  /// Update current search index
  void updateSearchIndex(int index) {
    _currentSearchIndex = index;
  }

  /// Navigate to next search result
  void navigateToNextSearchResult(List<SearchModel> searchResults) {
    if (searchResults.isEmpty) return;
    _alignSpinePageToCurrentSearchResult(searchResults);

    final currentResult = searchResults[_currentSearchIndex];
    final currentPageIndex = currentResult.pageIndex - 1;
    final highlightsOnCurrentPage = _pageHighlights[currentPageIndex] ?? [];
    final currentHighlightIndex = _highlightIndexPerPage[currentPageIndex] ?? 0;
    
    // Check if there's a next highlight on the current page
    if (currentHighlightIndex < highlightsOnCurrentPage.length - 1) {
      // Move to next highlight on same page
      _highlightIndexPerPage[currentPageIndex] = currentHighlightIndex + 1;
      // Update current page to ensure we're tracking the right page
      _currentPage = currentPageIndex;
      _emitSearchVisualRefresh();
      _emitPageChanged(currentPageIndex);
      return;
    }
    if (_currentSearchIndex < searchResults.length - 1) {
      // Skip repeated same-page hits that belong to already-highlighted paragraph anchors.
      int nextIndex = _currentSearchIndex + 1;
      while (nextIndex < searchResults.length &&
          searchResults[nextIndex].pageIndex - 1 == currentPageIndex) {
        nextIndex++;
      }
      if (nextIndex < searchResults.length) {
        _currentSearchIndex = nextIndex;
        highlightContent(
          searchResults[_currentSearchIndex].pageIndex,
          _currentSearchTerm,
          highlightIndexOnTargetPage: 0,
          reuseExistingHighlights: true,
        );
      }
    }
  }

  /// Navigate to previous search result
  void navigateToPreviousSearchResult(List<SearchModel> searchResults) {
    if (searchResults.isEmpty) return;
    _alignSpinePageToCurrentSearchResult(searchResults);

    final currentResult = searchResults[_currentSearchIndex];
    final currentPageIndex = currentResult.pageIndex - 1;
    final currentHighlightIndex = _highlightIndexPerPage[currentPageIndex] ?? 0;

    // Check if there's a previous highlight on the current page
    if (currentHighlightIndex > 0) {
      // Move to previous highlight on same page
      _highlightIndexPerPage[currentPageIndex] = currentHighlightIndex - 1;
      // Update current page to ensure we're tracking the right page
      _currentPage = currentPageIndex;
      _emitSearchVisualRefresh();
      _emitPageChanged(currentPageIndex);
      return;
    }
    if (_currentSearchIndex > 0) {
      int prevIndex = _currentSearchIndex - 1;
      while (prevIndex >= 0 &&
          searchResults[prevIndex].pageIndex - 1 == currentPageIndex) {
        prevIndex--;
      }

      if (prevIndex >= 0) {
        _currentSearchIndex = prevIndex;
        final previousPageIndex = searchResults[_currentSearchIndex].pageIndex - 1;
        final highlightsOnPreviousPage = _pageHighlights[previousPageIndex] ?? [];
        final int targetHighlightIndex = highlightsOnPreviousPage.isNotEmpty
            ? highlightsOnPreviousPage.length - 1
            : 0;
        highlightContent(
          searchResults[_currentSearchIndex].pageIndex,
          _currentSearchTerm,
          highlightIndexOnTargetPage: targetHighlightIndex,
          reuseExistingHighlights: highlightsOnPreviousPage.isNotEmpty,
        );
      }
    }
  }
  
  /// Navigate to a specific search result by index
  Future<void> navigateToSearchResult(int resultIndex) async {
    if (resultIndex < 0 || resultIndex >= _currentSearchResults.length) return;
    
    _currentSearchIndex = resultIndex;
    await highlightContent(
      _currentSearchResults[resultIndex].pageIndex,
      _currentSearchTerm,
    );
  }

  /// Handle iOS slider change with debounce
  void handleIOSSliderChange(double page, VoidCallback onJump) {
    _iosSliderDebounceTimer?.cancel();
    // Debounce the jump
    _iosSliderDebounceTimer = Timer(const Duration(milliseconds: 150), () {
      onJump();
    });
  }

  /// Cancel iOS slider debounce timer
  void cancelIOSSliderDebounce() {
    _iosSliderDebounceTimer?.cancel();
    _iosSliderDebounceTimer = null;
  }

  @override
  Future<void> close() {
    _iosSliderDebounceTimer?.cancel();
    _bookmarkCheckTimer?.cancel();
    _historySaveTimer?.cancel();
    // Save history one final time before closing
    saveCurrentHistory();
    return super.close();
  }

  // Store initial navigation info for after loading
  String? _pendingChapterFileName;
  int? _pendingInitialPage;
  
  /// Initialize EPUB loading from different sources
  Future<void> initializeEpubLoading({
    String? bookPath,
    String? bookmarkPath,
    String? bookmarkFileName,
    String? historyPath,
    String? searchPath,
    String? tocPath,
    String? deepLinkPath,
    String? tocChapterFileName,
    String? deepLinkFileName,
    int? initialPage,
  }) async {
    String? pathToLoad;
    
    // Clear any pending navigation
    _pendingChapterFileName = null;
    _pendingInitialPage = null;
    
    // Determine which source to load from (priority order)
    if (bookmarkPath != null) {
      pathToLoad = bookmarkPath;
      // Store bookmark file name if provided (takes priority over initial page)
      if (bookmarkFileName != null) {
        _pendingChapterFileName = bookmarkFileName;
      }
    } else if (tocPath != null) {
      pathToLoad = tocPath;
      // Store chapter file name for TOC navigation
      if (tocChapterFileName != null) {
        _pendingChapterFileName = tocChapterFileName;
      }
    } else if (searchPath != null) {
      pathToLoad = searchPath;
    } else if (historyPath != null) {
      pathToLoad = historyPath;
    } else if (deepLinkPath != null) {
      pathToLoad = deepLinkPath;
      // Store deep link file name if provided (takes priority over initial page)
      if (deepLinkFileName != null) {
        _pendingChapterFileName = deepLinkFileName;
      }
    } else if (bookPath != null) {
      pathToLoad = bookPath;
    }
    
    // Store initial page if provided (only if no file name navigation)
    // Note: bookmarkFileName, tocChapterFileName, and deepLinkFileName all set _pendingChapterFileName
    if (initialPage != null && _pendingChapterFileName == null) {
      _pendingInitialPage = initialPage;
    }

    if (pathToLoad != null) {
      await loadAndParseEpub('assets/epub/$pathToLoad');
    }
  }
  
  /// Handle post-load navigation (called after EPUB is loaded)
  Future<void> handlePostLoadNavigation() async {
    // Handle chapter file name navigation (for TOC)
    if (_pendingChapterFileName != null) {
      await jumpToPage(
        chapterFileName: _pendingChapterFileName,
        tryChapterTextPrefixFallback: true,
      );
      _pendingChapterFileName = null;
    }
    // Handle initial page navigation (for bookmark, history, search)
    else if (_pendingInitialPage != null) {
      await jumpToPage(newPage: _pendingInitialPage);
      _pendingInitialPage = null;
    }
  }


  _saveStyleHelperToPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    final styleJson = styleHelper.toJson();
    prefs.setString('styleHelper', jsonEncode(styleJson));
  }

  Future<void> loadUserPreferences() async {
    StyleHelper.loadFromPrefs().then((_) {
      _cachedFontSize = styleHelper.fontSize;
      _cachedLineHeight = styleHelper.lineSpace;
      _cachedFontFamily = styleHelper.fontFamily;
      _cachedBackgroundColor = styleHelper.backgroundColor;
      _cachedUseCustomBackgroundColor = styleHelper.useCustomBackgroundColor;
      _cachedUseUniformTextColor = styleHelper.useUniformTextColor;
      _cachedUniformTextColor = styleHelper.uniformTextColor;
      _cachedHideArabicDiacritics = styleHelper.hideArabicDiacritics;
      
      emit(EpubViewerState.styleChanged(
        fontSize: styleHelper.fontSize,
        lineHeight: styleHelper.lineSpace,
        fontFamily: styleHelper.fontFamily,
        backgroundColor: styleHelper.backgroundColor,
        useCustomBackgroundColor: styleHelper.useCustomBackgroundColor,
        useUniformTextColor: styleHelper.useUniformTextColor,
        uniformTextColor: styleHelper.uniformTextColor,
        hideArabicDiacritics: styleHelper.hideArabicDiacritics,
      ),);
    });
  }

  /// Persist current page for quick resume using injected page storage
  Future<void> saveCurrentPageProgress() async {
    final bookPath = _assetPath;
    if (bookPath == null) return;

    final cleanPath = bookPath.replaceFirst('assets/epub/', '');
    await persistence.pageProgressStore.saveLastPage(cleanPath, _currentPage.toDouble());
  }

  /// Apply text processing (e.g., removing diacritics) before rendering HTML
  String processHtmlContent(String content, {required bool hideArabicDiacritics}) {
    if (hideArabicDiacritics) {
      return ArabicTextHelper.removeArabicDiacritics(content);
    }
    return content;
  }

  Future<void> addBookmark(EpubBookmark bookmark) async {
    try {
      final success = await persistence.bookmarkDataSource.saveBookmark(bookmark);
      emit(EpubViewerState.bookmarkAdded(status: success ? 1 : -1));
    } catch (error) {
      if (error is Exception) {
        emit(EpubViewerState.error(error: error.toString()));
      }
    }
  }


  Future<void> addHistory(EpubHistoryEntry history) async {
    try {
      final success = await persistence.historyDataSource.saveHistory(history);
      emit(EpubViewerState.historyAdded(status: success ? 1 : -1));
    } catch (error) {
      if (error is Exception) {
        emit(EpubViewerState.error(error: error.toString()));
      }
    }
  }
  
  /// Save current reading position to history
  Future<void> saveCurrentHistory() async {
    if (_assetPath == null || _cachedBookTitle.isEmpty) return;
    
    // Extract just the filename from the asset path (e.g., 'assets/epub/1.epub' -> '1.epub')
    final String bookPath = _assetPath!.replaceFirst('assets/epub/', '');
    
    // Find previous heading for history title
    final String? headingTitle = findPreviousHeading(_currentPage);
    final String historyTitle = headingTitle ?? 'علامة مرجعية على كتاب $_cachedBookTitle';
    
    final history = EpubHistoryEntry(
      title: historyTitle,
      bookName: _cachedBookTitle,
      bookPath: bookPath,
      pageIndex: _currentPage.toString(),
    );
    
    await addHistory(history);
  }

  Future<void> openEpubByChapter(EpubChapter item) async {
    for (final String fileName in _spineHtmlFileName!) {
      if (fileName == item.ContentFileName) {
        final int spineNumber = await findPageIndexInEpub(_epubBook!, fileName);
        _currentPage = spineNumber;
        _emitPageChanged(spineNumber);

        if (_assetPath != null) {
          final String bookPath = _assetPath!.replaceFirst('assets/epub/', '');
          _scheduleBookmarkCheck(bookPath);
        }
        break;
      }
    }
  }

  Future<void> openEpubByName(String chapterName) async {
    for (final String fileName in _spineHtmlFileName!) {
      if (fileName == chapterName) {
        final int spineNumber = await findPageIndexInEpub(_epubBook!, fileName);
        _currentPage = spineNumber;
        _emitPageChanged(spineNumber);

        if (_assetPath != null) {
          final String bookPath = _assetPath!.replaceFirst('assets/epub/', '');
          _scheduleBookmarkCheck(bookPath);
        }
        break;
      }
    }
  }


  Future<void> searchUsingHtmlList(String searchTerm) async {
    if (_assetPath == null || searchTerm.isEmpty || _spineHtmlContent == null) {
      return; // Ensure there is content to search and a term to search for
    }

    try {
      // Store search term
      _currentSearchTerm = searchTerm;
      
      // Store original content if not already stored (first search)
      if (_originalContent.isEmpty && _cachedContent.isNotEmpty) {
        _originalContent = List<String>.from(_cachedContent);
      }
      
      // Assuming searchHtmlContents expects the book title, which we stored in _bookTitle
      final List<SearchModel> results = await persistence.searchService.searchHtmlContents(_spineHtmlContent!, searchTerm);

      // Store search results
      _currentSearchResults = results;
      
      // Reset search index when new results are found
      _currentSearchIndex = 0;
      _highlightIndexPerPage.clear();

      // Emit the search results to the state
      emit(EpubViewerState.searchResultsFound(searchResults: results));
      
      // Auto-highlight first result if available
      if (results.isNotEmpty) {
        await highlightContent(results[0].pageIndex, searchTerm);
      }
    } catch (error) {
      emit(EpubViewerState.error(error: error.toString()));
    }
  }

  bool _canReuseSearchHighlights(String normalizedSearchTerm, int targetPageIndex) {
    if (_lastSearchHighlightNormalizedTerm.isEmpty ||
        normalizedSearchTerm != _lastSearchHighlightNormalizedTerm) {
      return false;
    }
    final spine = _spineHtmlContent;
    if (spine == null || spine.isEmpty) return false;
    if (_cachedContent.isEmpty || _cachedContent.length != spine.length) {
      return false;
    }
    final anchors = _pageHighlights[targetPageIndex];
    return anchors != null && anchors.isNotEmpty;
  }

  Future<void> _reuseSearchHighlightJump({
    required int targetPageIndex,
    required int highlightIndexOnTargetPage,
  }) async {
    final anchors = _pageHighlights[targetPageIndex]!;
    final idx = highlightIndexOnTargetPage.clamp(0, anchors.length - 1);
    _highlightIndexPerPage[targetPageIndex] = idx;
    if (_currentPage != targetPageIndex) {
      _currentPage = targetPageIndex;
    }
    _applyActiveSearchVisualInPlace(_cachedContent);
    _cachedContent = List<String>.from(_cachedContent);

    if (kDebugMode) {
      final activeId =
          anchors.isNotEmpty && idx < anchors.length ? anchors[idx] : null;
      debugPrint(
        '[epub_nav] highlightContent reuse jump: targetSpineIndex=$targetPageIndex '
        'activeIndex=$idx activeId=$activeId _currentPage=$_currentPage',
      );
    }

    emit(EpubViewerState.contentHighlighted(
      content: _cachedContent,
      highlightedIndex: targetPageIndex,
      pageHighlights: _pageHighlights,
    ));
    _suppressScrollPageSyncUntil =
        DateTime.now().add(const Duration(milliseconds: 450));
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> highlightContent(
    int pageIndex,
    String searchTerm, {
    int? highlightIndexOnTargetPage,
    bool reuseExistingHighlights = false,
  }) async {
    if (_spineHtmlContent == null || _spineHtmlContent!.isEmpty) return;

    // Decode HTML entities and remove extra HTML tags from searchTerm
    var decodedSearchTerm = html_parser.parse(searchTerm).documentElement?.text ?? '';

    // Normalize the search term by removing diacritics
    final normalizedSearchTerm = persistence.searchService.removeArabicDiacritics(decodedSearchTerm);

    final int targetPageIndex = pageIndex - 1;

    if (reuseExistingHighlights &&
        highlightIndexOnTargetPage != null &&
        _canReuseSearchHighlights(normalizedSearchTerm, targetPageIndex)) {
      await _reuseSearchHighlightJump(
        targetPageIndex: targetPageIndex,
        highlightIndexOnTargetPage: highlightIndexOnTargetPage,
      );
      return;
    }

    final bool verboseAllahDebug = normalizedSearchTerm.trim() == 'الله';
    if (verboseAllahDebug) {
      debugPrint('🔎 [highlight] term="$normalizedSearchTerm" pageIndex=$pageIndex');
    }

    // Create a new list to store updated content
    final List<String> updatedContent = [];

    // Map to track page highlights: key = page index, value = list of highlight IDs
    final Map<int, List<String>> pageHighlights = {};

    // Global counter for unique IDs across all pages
    int globalCounter = 0;

    // Apply highlighting to each page content
    for (int pageIdx = 0; pageIdx < _spineHtmlContent!.length; pageIdx++) {
      final content = _spineHtmlContent![pageIdx];

      // Convert Latin numbers to Arabic in the content before highlighting
      final convertedContent = convertLatinNumbersToArabic(content);

      // Remove diacritics from the content for searching
      final normalizedContent = persistence.searchService.removeArabicDiacritics(convertedContent);

      final int pageMatchCount =
          _countMatchesInContent(normalizedContent, normalizedSearchTerm);
      // Get the positions of matches in the normalized content
      final highlightedContent = _applyHighlightingUsingMapping(convertedContent, normalizedContent, normalizedSearchTerm, globalCounter);

      updatedContent.add(highlightedContent);

      // Extract highlight IDs for this page
      final List<String> pageHighlightIds = _extractHighlightIdsFromContent(highlightedContent);
      if (pageHighlightIds.isNotEmpty) {
        pageHighlights[pageIdx] = pageHighlightIds;
      }
      if (verboseAllahDebug && pageMatchCount > 0) {
        debugPrint(
          '🔎 [highlight] page=${pageIdx + 1} matches=$pageMatchCount anchors=${pageHighlightIds.length} ids=$pageHighlightIds',
        );
      }

      // Update global counter by counting the actual matches found in this page
      globalCounter += pageMatchCount;

      // Yield every page so the UI thread can repaint (spinner / overlay stay fluid).
      if (pageIdx > 0) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    // Store page highlights
    _pageHighlights = pageHighlights;

    final anchorsOnTarget = pageHighlights[targetPageIndex] ?? const <String>[];
    final int rawIndex = highlightIndexOnTargetPage ?? 0;
    final int resolvedHighlightIndex = anchorsOnTarget.isEmpty
        ? 0
        : rawIndex.clamp(0, anchorsOnTarget.length - 1);
    _highlightIndexPerPage[targetPageIndex] = resolvedHighlightIndex;

    // Update current page if needed
    if (_currentPage != targetPageIndex) {
      _currentPage = targetPageIndex;
    }

    _applyActiveSearchVisualInPlace(updatedContent);

    // Cache highlighted content
    _cachedContent = updatedContent;
    _lastSearchHighlightNormalizedTerm = normalizedSearchTerm;

    if (kDebugMode) {
      final idsHere = pageHighlights[targetPageIndex] ?? const <String>[];
      final idx = _highlightIndexPerPage[targetPageIndex] ?? 0;
      final activeId =
          idsHere.isNotEmpty && idx < idsHere.length ? idsHere[idx] : null;
      debugPrint(
        '[epub_nav] highlightContent emit: targetSpineIndex=$targetPageIndex '
        '(param pageIndex=$pageIndex 1-based) '
        'anchorIdsOnTargetPage=${idsHere.length} activeIndex=$idx activeId=$activeId '
        'allIds=$idsHere _currentPage=$_currentPage',
      );
    }

    // Emit the new state with updated content and page highlights map
    emit(EpubViewerState.contentHighlighted(
        content: updatedContent,
        highlightedIndex: targetPageIndex,
        pageHighlights: pageHighlights
    ));
    _suppressScrollPageSyncUntil =
        DateTime.now().add(const Duration(milliseconds: 450));
  }

  String _applyHighlightingUsingMapping(String originalContent, String normalizedContent, String normalizedSearchTerm, int globalCounter) {
    final RegExp searchRegex = RegExp(RegExp.escape(normalizedSearchTerm), caseSensitive: false);

    final List<Match> matches = searchRegex.allMatches(normalizedContent).toList();
    if (matches.isEmpty) return originalContent;

    // Create a mapping between originalContent and normalizedContent indices
    // This enhanced mapping handles both character removals (diacritics) and replacements (hamza normalization)
    Map<int, int> indexMapping = {};
    int originalIndex = 0;
    int normalizedIndex = 0;

    while (originalIndex < originalContent.length && normalizedIndex < normalizedContent.length) {
      final originalChar = originalContent[originalIndex];
      final normalizedChar = normalizedContent[normalizedIndex];

      if (originalChar == normalizedChar) {
        // Characters match exactly - advance both indices
        indexMapping[normalizedIndex] = originalIndex;
        normalizedIndex++;
        originalIndex++;
      } else if (_isArabicDiacritic(originalChar)) {
        // Original character is a diacritic (removed in normalization) - skip it
        originalIndex++;
      } else if (_isHamzaNormalization(originalChar, normalizedChar)) {
        // Original character is a hamza form that got normalized to alef - map and advance both
        indexMapping[normalizedIndex] = originalIndex;
        normalizedIndex++;
        originalIndex++;
      } else {
        // Characters don't match and it's not a known normalization - advance original only
        originalIndex++;
      }
    }

    String highlightedContent = originalContent;
    int offset = 0;
    int counter = globalCounter; // Use the global counter passed from parent method

    final bool verboseAllahDebug = normalizedSearchTerm.trim() == 'الله';
    int reusedParagraphAnchorCount = 0;
    int addedParagraphAnchorCount = 0;

    for (final match in matches) {
      if (!indexMapping.containsKey(match.start) || !indexMapping.containsKey(match.end - 1)) {
        continue; // Skip if mapping is missing
      }

      final int matchStart = indexMapping[match.start]! + offset;
      final int matchEnd = indexMapping[match.end - 1]! + 1 + offset;

      if (matchStart < 0 || matchEnd > highlightedContent.length) continue;

      // Extract the actual matched word from the original content
      final originalMatch = highlightedContent.substring(matchStart, matchEnd);

      // Find the parent block tag that contains this match
      final parentBlockTagInfo = _findParentBlockTag(highlightedContent, matchStart);

      if (parentBlockTagInfo != null) {
        // Several matches in one paragraph share the same opening block tag.
        // Replacing id="highlight_*" on each match drops earlier anchors and breaks
        // flutter_html AnchorKey lookup — keep the first id, only add <mark> for later hits.
        final bool blockAlreadyHasHighlightId = RegExp(r'\bid="highlight_\d+"')
            .hasMatch(parentBlockTagInfo.blockTag);

        var blockTagLengthDiff = 0;
        if (!blockAlreadyHasHighlightId) {
          final String blockTagWithId =
              _addIdToBlockTag(parentBlockTagInfo.blockTag, counter);
          highlightedContent = highlightedContent.replaceRange(
            parentBlockTagInfo.startIndex,
            parentBlockTagInfo.endIndex,
            blockTagWithId,
          );
          blockTagLengthDiff =
              blockTagWithId.length -
              (parentBlockTagInfo.endIndex - parentBlockTagInfo.startIndex);
          offset += blockTagLengthDiff;
          addedParagraphAnchorCount++;
        } else {
          reusedParagraphAnchorCount++;
          if (verboseAllahDebug) {
            final existingIdMatch = RegExp(r'id="(highlight_\d+)"')
                .firstMatch(parentBlockTagInfo.blockTag);
            debugPrint(
              '🔁 [highlight] same paragraph; reuse anchor=${existingIdMatch?.group(1) ?? "unknown"} counter=$counter',
            );
          }
        }

        final String markedText = '<mark>$originalMatch</mark>';
        final int newMatchStart = matchStart + blockTagLengthDiff;
        final int newMatchEnd = newMatchStart + originalMatch.length;

        highlightedContent =
            highlightedContent.replaceRange(newMatchStart, newMatchEnd, markedText);

        final int markLengthDiff = markedText.length - originalMatch.length;
        offset += markLengthDiff;

        counter++;
      } else {
        // Fallback: if no parent p tag found, use the original approach
        final String replacement = '<p id="highlight_$counter" class="inline"><mark>$originalMatch</mark>';
        counter++; // Increment counter for next unique ID

        // Replace in the content
        highlightedContent = highlightedContent.replaceRange(matchStart, matchEnd, replacement);

        // Adjust offset to account for length increase due to <block> tags
        offset += replacement.length - originalMatch.length;
      }
    }

    if (verboseAllahDebug) {
      debugPrint(
        '🔎 [highlight] totalMatches=${matches.length} addedAnchors=$addedParagraphAnchorCount reusedParagraphAnchors=$reusedParagraphAnchorCount',
      );
    }

    return highlightedContent;
  }

  /// Find the parent block tag that contains the given position
  _BlockTagInfo? _findParentBlockTag(String content, int position) {
    // List of common block-level HTML tags
    final List<String> blockTags = [
      'p', 'div', 'section', 'article', 'header', 'footer', 'main', 'aside',
      'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'blockquote', 'pre', 'form',
      'table', 'ul', 'ol', 'li', 'fieldset', 'legend', 'figure', 'figcaption'
    ];
    
    int tagStart = -1;
    int tagEnd = -1;
    String? foundTagName;
    
    // Look backwards from the position to find the opening block tag
    for (int i = position; i >= 0; i--) {
      for (final tagName in blockTags) {
        if (i >= tagName.length + 1 && 
            content.substring(i - tagName.length, i + 1) == '<$tagName') {
          tagStart = i - tagName.length;
          foundTagName = tagName;
          break;
        }
      }
      if (tagStart != -1) break;
    }
    
    if (tagStart == -1 || foundTagName == null) return null;
    
    // Find the closing tag
    final String closingTag = '</$foundTagName>';
    for (int i = position; i < content.length; i++) {
      if (i + closingTag.length <= content.length && 
          content.substring(i, i + closingTag.length) == closingTag) {
        tagEnd = i + closingTag.length;
        break;
      }
    }
    
    if (tagEnd == -1) return null;
    
    final String blockTag = content.substring(tagStart, tagEnd);
    return _BlockTagInfo(blockTag, tagStart, tagEnd);
  }

  /// Add id attribute to a block tag
  String _addIdToBlockTag(String blockTag, int counter) {
    // Check if the block tag already has an id attribute
    if (blockTag.contains('id=')) {
      // If it already has an id, replace it
      return blockTag.replaceFirst(RegExp(r'id="[^"]*"'), 'id="highlight_$counter"');
    } else {
      // Find the opening tag and add id after it
      final int insertIndex = blockTag.indexOf('<') + 1;
      // Find the end of the tag name (space, >, or /)
      int tagEndIndex = insertIndex;
      while (tagEndIndex < blockTag.length && 
             blockTag[tagEndIndex] != ' ' && 
             blockTag[tagEndIndex] != '>' && 
             blockTag[tagEndIndex] != '/') {
        tagEndIndex++;
      }
      return blockTag.substring(0, tagEndIndex) + ' id="highlight_$counter"' + blockTag.substring(tagEndIndex);
    }
  }

  /// Helper method to count matches in content for updating global counter
  int _countMatchesInContent(String normalizedContent, String normalizedSearchTerm) {
    final RegExp searchRegex = RegExp(RegExp.escape(normalizedSearchTerm), caseSensitive: false);
    final matches = searchRegex.allMatches(normalizedContent);
    return matches.length;
  }

  /// Helper method to extract highlight IDs from content
  List<String> _extractHighlightIdsFromContent(String highlightedContent) {
    final RegExp highlightRegex = RegExp(r'id="highlight_(\d+)"');
    final matches = highlightRegex.allMatches(highlightedContent);
    
    final List<String> highlightIds = [];
    for (final match in matches) {
      final highlightId = 'highlight_${match.group(1)}';
      highlightIds.add(highlightId);
    }
    
    return highlightIds;
  }

  /// Helper method to get the next counter value based on the highlighted content
  int _getNextCounterValue(String highlightedContent) {
    // Find all highlight IDs in the content and get the highest number
    final RegExp highlightRegex = RegExp(r'id="highlight_(\d+)"');
    final matches = highlightRegex.allMatches(highlightedContent);
    
    int maxCounter = 0;
    for (final match in matches) {
      final counterValue = int.tryParse(match.group(1) ?? '0') ?? 0;
      if (counterValue > maxCounter) {
        maxCounter = counterValue;
      }
    }
    
    // Return the next available counter value
    return maxCounter + 1;
  }
  /// Helper method to check if a character is an Arabic diacritic
  bool _isArabicDiacritic(String char) {
    final int codeUnit = char.codeUnitAt(0);
    return (codeUnit >= 0x064B && codeUnit <= 0x065F) || // Main diacritics range
        (codeUnit >= 0x0610 && codeUnit <= 0x061A) || // Extended diacritics
        (codeUnit >= 0x06D6 && codeUnit <= 0x06DC) || // Additional diacritics
        (codeUnit >= 0x06DF && codeUnit <= 0x06E8) || // More diacritics
        (codeUnit >= 0x06EA && codeUnit <= 0x06ED);   // Final diacritics range
  }

  /// Helper method to check if original character is a hamza form that got normalized to the normalized character
  bool _isHamzaNormalization(String originalChar, String normalizedChar) {
    // Check if normalized char is alef (ا) and original is an alef-based hamza form
    if (normalizedChar == 'ا') {
      return originalChar == 'ء' ||  // hamza -> alef
          originalChar == 'آ' ||  // alef with madda -> alef
          originalChar == 'أ' ||  // alef with hamza above -> alef
          originalChar == 'إ';    // alef with hamza below -> alef
    }

    // Check if normalized char is waw (و) and original is waw with hamza (ؤ)
    if (normalizedChar == 'و' && originalChar == 'ؤ') {
      return true;  // waw with hamza -> waw
    }

    // Check if normalized char is yeh (ي) and original is yeh with hamza (ئ)
    if (normalizedChar == 'ي' && originalChar == 'ئ') {
      return true;  // yeh with hamza -> yeh
    }

    // Check if normalized char is heh (ه) and original is teh marbuta (ة)
    if (normalizedChar == 'ه' && originalChar == 'ة') {
      return true;  // teh marbuta -> heh
    }

    return false;
  }



}