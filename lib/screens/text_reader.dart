import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../app.dart';
import '../models/annotation.dart';
import '../models/book.dart';
import '../services/library_store.dart';
import '../services/paginator.dart';
import '../services/settings.dart';
import '../services/text_book.dart';
import '../widgets/annotation_dialogs.dart';
import 'reader_screen.dart';

/// Trình đọc sách chữ (EPUB, TXT, HTML) với cỡ chữ, màu nền tuỳ chỉnh.
class TextReaderScreen extends StatefulWidget {
  const TextReaderScreen({super.key, required this.book, this.jumpTo});
  final Book book;
  final int? jumpTo;

  @override
  State<TextReaderScreen> createState() => _TextReaderScreenState();
}

class _TextReaderScreenState extends State<TextReaderScreen> {
  final _scroll = ItemScrollController();
  final _positions = ItemPositionsListener.create();
  late LibraryStore _store;
  late AppSettings _settings;
  TextBook? _tb;
  Object? _error;
  bool _chrome = true;
  int _current = 0;
  int _lastVisible = 0;
  Timer? _saveTimer;
  Map<int, List<Annotation>> _byPara = const {};
  List<Annotation> _anns = const [];
  Set<int> _marks = const {};

  // Chế độ lật trang.
  List<TextPage> _pages = const [];
  String _pagesKey = '';
  String _layoutSig = '';
  PageController? _pageCtl;
  int _page = 0;
  double _downX = 0.5;
  DateTime _lastTap = DateTime(0);
  bool _keepChrome = false; // nhảy trang bằng thanh trượt / mục lục: không ẩn thanh công cụ

  bool get _paged => _settings.pageTurn;

  Book get book => widget.book;

  @override
  void initState() {
    super.initState();
    _current = widget.jumpTo ?? book.position;
    _positions.itemPositions.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final s = AppScope.of(context);
    _store = s.store;
    _settings = s.settings;
    _store.removeListener(_onStore);
    _store.addListener(_onStore);
    _indexAnnotations();
    if (_tb == null && _error == null) _load();
  }

  Future<void> _load() async {
    try {
      final tb = await _store.loadTextBook(book);
      if (!mounted) return;
      setState(() {
        _tb = tb;
        _current = _current.clamp(0, tb.paragraphs.isEmpty ? 0 : tb.paragraphs.length - 1);
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _onStore() {
    if (!mounted) return;
    setState(_indexAnnotations);
  }

  void _indexAnnotations() {
    _anns = _store.annotationsFor(book.id);
    final m = <int, List<Annotation>>{};
    for (final a in _anns) {
      if (a.kind == AnnotationKind.bookmark) continue;
      (m[a.section] ??= []).add(a);
    }
    _byPara = m;
    _marks = {
      for (final a in _anns)
        if (a.kind == AnnotationKind.bookmark) a.section,
    };
    // Dấu trang và ô ghi chú chiếm chỗ trên trang: đổi thì phải chia trang lại.
    _layoutSig = [
      for (final a in _anns)
        if (a.kind == AnnotationKind.bookmark || (a.kind == AnnotationKind.note && !a.hasRange))
          '${a.kind.index}:${a.section}:${a.note.hashCode}',
    ].join(',');
  }

  void _onScroll() {
    final tb = _tb;
    if (tb == null || tb.paragraphs.isEmpty) return;
    final visible = _positions.itemPositions.value.where((p) => p.itemTrailingEdge > 0.02 && p.itemLeadingEdge < 0.98);
    if (visible.isEmpty) return;
    var first = visible.first;
    var last = visible.first.index;
    for (final p in visible) {
      if (p.index < first.index) first = p;
      if (p.index > last) last = p.index;
    }
    if (first.index != _current || last != _lastVisible) {
      setState(() {
        _current = first.index;
        _lastVisible = last;
      });
      _saveTimer?.cancel();
      _saveTimer = Timer(const Duration(milliseconds: 700), _savePosition);
    }
  }

  void _savePosition() {
    final tb = _tb;
    if (tb == null) return;
    final total = tb.paragraphs.length;
    final atEnd = _lastVisible >= total - 1;
    _store.savePosition(
      book,
      position: _current,
      total: total,
      progress: atEnd ? 1 : (total <= 1 ? 1 : _current / (total - 1)),
    );
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    if (_tb != null) _savePosition();
    _positions.itemPositions.removeListener(_onScroll);
    _store.removeListener(_onStore);
    _pageCtl?.dispose();
    super.dispose();
  }

  void _jump(int index) {
    final tb = _tb;
    if (tb == null || tb.paragraphs.isEmpty) return;
    index = index.clamp(0, tb.paragraphs.length - 1);
    if (_paged) {
      final ctl = _pageCtl;
      if (ctl == null || !ctl.hasClients || _pages.isEmpty) {
        setState(() => _current = index);
        return;
      }
      final target = pageOfParagraph(_pages, index);
      _keepChrome = target != _page;
      ctl.jumpToPage(target);
      return;
    }
    _scroll.jumpTo(index: index);
  }

  // ------------------------------------------------------------- lật trang

  /// Chia trang lại khi cỡ màn hình, cỡ chữ hay ghi chú thay đổi; giữ nguyên đoạn đang đọc.
  void _ensurePages(TextBook tb, PageLayout layout, String key) {
    if (key == _pagesKey && _pageCtl != null) return;
    _pagesKey = key;
    _pages = paginate(
      tb,
      layout,
      notesFor: (i) => [
        for (final a in _byPara[i] ?? const <Annotation>[])
          if (!a.hasRange && a.kind == AnnotationKind.note) a.note,
      ],
      bookmarked: _marks.contains,
    );
    _page = pageOfParagraph(_pages, _current).clamp(0, _pages.isEmpty ? 0 : _pages.length - 1);
    if (_pages.isNotEmpty) _lastVisible = _pages[_page].lastPara;
    final old = _pageCtl;
    _pageCtl = PageController(initialPage: _page);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      old?.dispose();
      if (mounted) setState(() {}); // số trang ở thanh dưới
    });
  }

  void _onPageChanged(int i) {
    if (i < 0 || i >= _pages.length) return;
    setState(() {
      _page = i;
      _current = _pages[i].anchorPara;
      _lastVisible = _pages[i].lastPara;
      if (!_keepChrome) _chrome = false; // lật trang thì ẩn thanh công cụ để đọc trọn trang
      _keepChrome = false;
    });
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 700), _savePosition);
  }

  void _turn(int delta) {
    final ctl = _pageCtl;
    if (ctl == null || !ctl.hasClients) return;
    final target = (_page + delta).clamp(0, _pages.length - 1);
    if (target != _page) {
      ctl.animateToPage(target, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
    }
  }

  /// Chạm cạnh trái/phải để lật trang, chạm giữa để hiện/ẩn thanh công cụ.
  void _onPageTap() {
    final now = DateTime.now();
    if (now.difference(_lastTap).inMilliseconds < 80) return; // một lần chạm báo hai nơi
    _lastTap = now;
    if (_downX < 0.28) {
      _turn(-1);
    } else if (_downX > 0.72) {
      _turn(1);
    } else {
      setState(() => _chrome = !_chrome);
    }
  }

  Widget _pagedBody(TextBook tb, TextStyle style, ReaderTheme theme, EdgeInsets outer) {
    const footer = 28.0;
    return LayoutBuilder(
      builder: (context, c) {
        final base = DefaultTextStyle.of(context).style;
        final scaler = MediaQuery.textScalerOf(context);
        final layout = PageLayout(
          style: base.merge(style),
          noteStyle: base.merge(noteTextStyle(style.fontSize!)),
          width: c.maxWidth - 40,
          height: c.maxHeight - outer.top - 12 - outer.bottom - footer,
          textScaler: scaler,
        );
        final key =
            '${layout.width.toStringAsFixed(1)}x${layout.height.toStringAsFixed(1)}|${style.fontSize}|'
            '${style.height}|${style.fontFamily}|$scaler|$_layoutSig';
        _ensurePages(tb, layout, key);
        final muted = TextStyle(color: style.color!.withValues(alpha: 0.55), fontSize: 12);
        return Listener(
          onPointerDown: (e) => _downX = e.localPosition.dx / c.maxWidth,
          child: PageView.builder(
            key: ValueKey(key),
            controller: _pageCtl,
            itemCount: _pages.length,
            onPageChanged: _onPageChanged,
            itemBuilder: (context, i) {
              final page = _pages[i];
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _onPageTap,
                child: ColoredBox(
                  color: theme.background,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(20, outer.top + 12, 20, outer.bottom),
                    child: Column(
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            physics: const NeverScrollableScrollPhysics(),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final sl in page.slices)
                                  _ParagraphView(
                                    key: ValueKey('${sl.para}:${sl.start}'),
                                    index: sl.para,
                                    start: sl.start,
                                    end: sl.end,
                                    paragraph: tb.paragraphs[sl.para],
                                    annotations: _byPara[sl.para] ?? const [],
                                    bookmarked: _marks.contains(sl.para),
                                    style: style,
                                    theme: theme,
                                    onToggleChrome: _onPageTap,
                                    onHighlight: (sel, withNote) => _addHighlight(sl.para, sel, withNote: withNote),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        SizedBox(
                          height: footer,
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  tb.chapterAt(page.firstPara),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: muted,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Text('${i + 1} / ${_pages.length}', style: muted),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  // ------------------------------------------------------------- thao tác

  Annotation? get _bookmarkHere => _anns
      .where((a) => a.kind == AnnotationKind.bookmark && a.section >= _current && a.section <= _lastVisible)
      .firstOrNull;

  void _toggleBookmark() {
    final existing = _bookmarkHere;
    if (existing != null) {
      _store.deleteAnnotation(existing);
      return;
    }
    final tb = _tb!;
    final p = tb.paragraphs[_current].text;
    _store.addAnnotation(
      book: book,
      kind: AnnotationKind.bookmark,
      section: _current,
      text: p.length > 80 ? '${p.substring(0, 80)}…' : p,
    );
  }

  Future<void> _addNoteHere() async {
    final r = await showNoteDialog(context, title: 'Ghi chú tại đây');
    if (r == null || r.note.isEmpty) return;
    final p = _tb!.paragraphs[_current].text;
    _store.addAnnotation(
      book: book,
      kind: AnnotationKind.note,
      section: _current,
      text: p.length > 120 ? '${p.substring(0, 120)}…' : p,
      note: r.note,
      color: r.color,
    );
  }

  Future<void> _addHighlight(int para, TextSelection sel, {required bool withNote}) async {
    final text = _tb!.paragraphs[para].text;
    final start = sel.start.clamp(0, text.length);
    final end = sel.end.clamp(0, text.length);
    if (end <= start) return;
    final quote = text.substring(start, end).trim();
    var note = '';
    var color = Annotation.defaultColor;
    if (withNote) {
      final r = await showNoteDialog(context, quote: quote);
      if (r == null) return;
      note = r.note;
      color = r.color;
    }
    _store.addAnnotation(
      book: book,
      kind: AnnotationKind.highlight,
      section: para,
      start: start,
      end: end,
      text: quote,
      note: note,
      color: color,
    );
  }

  String _label(int para) {
    final tb = _tb;
    if (tb == null) return '';
    final pct = tb.paragraphs.length <= 1 ? 100 : (para * 100 / (tb.paragraphs.length - 1)).round();
    final ch = tb.chapterAt(para);
    return ch.isEmpty ? '$pct%' : '$pct% · ${ch.length > 28 ? '${ch.substring(0, 28)}…' : ch}';
  }

  void _openNavigator(int tab) {
    final tb = _tb;
    if (tb == null) return;
    showReaderNavigator(
      context,
      book: book,
      toc: [for (final t in tb.toc) TocItem(t.title, t.paragraph, level: t.level)],
      initialTab: tab,
      currentSection: _current,
      sectionLabel: (p) {
        final pct = tb.paragraphs.length <= 1 ? 100 : (p * 100 / (tb.paragraphs.length - 1)).round();
        return '$pct%';
      },
      onJump: _jump,
    );
  }

  void _showDisplaySettings() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => ListenableBuilder(
        listenable: _settings,
        builder: (context, _) => SafeArea(
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, icon: Icon(Icons.swap_vert), label: Text('Cuộn dọc')),
                      ButtonSegment(value: true, icon: Icon(Icons.auto_stories_outlined), label: Text('Lật trang')),
                    ],
                    selected: {_settings.pageTurn},
                    onSelectionChanged: (v) => _settings.pageTurn = v.first,
                  ),
                  const SizedBox(height: 12),
                  Text('Cỡ chữ: ${_settings.fontSize.round()}'),
                  Slider(
                    value: _settings.fontSize,
                    min: 12,
                    max: 34,
                    divisions: 22,
                    onChanged: (v) => _settings.fontSize = v,
                  ),
                  Text('Giãn dòng: ${_settings.lineHeight.toStringAsFixed(1)}'),
                  Slider(
                    value: _settings.lineHeight,
                    min: 1.2,
                    max: 2.4,
                    divisions: 12,
                    onChanged: (v) => _settings.lineHeight = v,
                  ),
                  const SizedBox(height: 4),
                  const Text('Font chữ'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final f in ReaderFont.values)
                        ChoiceChip(
                          label: Text(f.label, style: TextStyle(fontFamily: f.family, fontSize: 15)),
                          selected: _settings.font == f,
                          onSelected: (_) => _settings.font = f,
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const Text('Màu nền'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      for (final t in ReaderTheme.values)
                        ChoiceChip(
                          label: Text(t.label, style: TextStyle(color: t.foreground)),
                          backgroundColor: t.background,
                          selectedColor: t.background,
                          selected: _settings.readerTheme == t,
                          onSelected: (_) => _settings.readerTheme = t,
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const Text('Màu chữ'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      _ColorDot(
                        color: _settings.readerTheme.foreground,
                        background: _settings.readerTheme.background,
                        label: 'Tự động',
                        selected: _settings.textColor == null,
                        onTap: () => _settings.textColor = null,
                      ),
                      for (final c in readerTextColors)
                        _ColorDot(
                          color: c,
                          background: _settings.readerTheme.background,
                          selected: _settings.textColor?.toARGB32() == c.toARGB32(),
                          onTap: () => _settings.textColor = c,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------- giao diện

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _settings,
      builder: (context, _) {
        final theme = _settings.readerTheme;
        final tb = _tb;
        final marked = _bookmarkHere != null;
        final fg = _settings.readerForeground;
        final style = TextStyle(
          fontSize: _settings.fontSize,
          height: _settings.lineHeight,
          color: fg,
          fontFamily: _settings.font.family,
        );
        final paged = _paged;
        final outer = MediaQuery.paddingOf(context);
        return Scaffold(
          backgroundColor: theme.background,
          // Lật trang: thanh công cụ nổi lên trên trang để trang không bị chia lại mỗi lần hiện/ẩn.
          extendBodyBehindAppBar: paged,
          extendBody: paged,
          appBar: _chrome
              ? AppBar(
                  backgroundColor: theme.background,
                  foregroundColor: fg,
                  title: Text(book.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  actions: [
                    IconButton(
                      tooltip: marked ? 'Bỏ đánh dấu trang' : 'Đánh dấu trang',
                      icon: Icon(
                        marked ? Icons.bookmark : Icons.bookmark_border,
                        color: marked ? Colors.redAccent : null,
                      ),
                      onPressed: tb == null ? null : _toggleBookmark,
                    ),
                    IconButton(
                      tooltip: 'Cỡ chữ & màu nền',
                      icon: const Icon(Icons.format_size),
                      onPressed: _showDisplaySettings,
                    ),
                    IconButton(
                      tooltip: 'Mục lục & ghi chú',
                      icon: const Icon(Icons.toc),
                      onPressed: tb == null ? null : () => _openNavigator(0),
                    ),
                  ],
                )
              : null,
          body: paged && _error == null && tb != null && tb.paragraphs.isNotEmpty
              ? _pagedBody(tb, style, theme, outer)
              : SafeArea(
                  bottom: false,
                  child: _error != null
                      ? Center(
                          child: Padding(padding: const EdgeInsets.all(24), child: Text('Không mở được sách: $_error')),
                        )
                      : tb == null
                      ? const Center(child: CircularProgressIndicator())
                      : tb.paragraphs.isEmpty
                      ? const Center(child: Text('Sách không có nội dung chữ.'))
                      : ScrollablePositionedList.builder(
                          itemScrollController: _scroll,
                          itemPositionsListener: _positions,
                          initialScrollIndex: _current.clamp(0, tb.paragraphs.length - 1),
                          padding: const EdgeInsets.fromLTRB(20, 12, 20, 80),
                          itemCount: tb.paragraphs.length,
                          itemBuilder: (context, i) => _ParagraphView(
                            key: ValueKey(i),
                            index: i,
                            paragraph: tb.paragraphs[i],
                            annotations: _byPara[i] ?? const [],
                            bookmarked: _anns.any((a) => a.kind == AnnotationKind.bookmark && a.section == i),
                            style: style,
                            theme: theme,
                            onToggleChrome: () => setState(() => _chrome = !_chrome),
                            onHighlight: (sel, withNote) => _addHighlight(i, sel, withNote: withNote),
                          ),
                        ),
                ),
          bottomNavigationBar: _chrome && tb != null && tb.paragraphs.isNotEmpty
              ? Material(
                  color: theme.background,
                  child: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 4, 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SliderTheme(
                                  data: SliderTheme.of(context).copyWith(trackHeight: 2),
                                  child: paged && _pages.length > 1
                                      ? Slider(
                                          value: _page.toDouble().clamp(0, (_pages.length - 1).toDouble()),
                                          max: (_pages.length - 1).toDouble(),
                                          onChanged: (v) => setState(() => _page = v.round()),
                                          onChangeEnd: (v) {
                                            _keepChrome = v.round() != _pageCtl?.page?.round();
                                            _pageCtl?.jumpToPage(v.round());
                                          },
                                        )
                                      : Slider(
                                          value: _current.toDouble().clamp(0, (tb.paragraphs.length - 1).toDouble()),
                                          max: (tb.paragraphs.length - 1).toDouble().clamp(1, double.infinity),
                                          onChanged: (v) => setState(() => _current = v.round()),
                                          onChangeEnd: (v) => _jump(v.round()),
                                        ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.only(left: 12),
                                  child: Text(
                                    paged && _pages.isNotEmpty
                                        ? 'Trang ${_page + 1} / ${_pages.length} · ${_label(_pages[_page].firstPara)}'
                                        : _label(_current),
                                    style: TextStyle(color: fg.withValues(alpha: 0.7), fontSize: 12),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Ghi chú tại đây',
                            color: fg,
                            icon: const Icon(Icons.note_add_outlined),
                            onPressed: _addNoteHere,
                          ),
                          IconButton(
                            tooltip: 'Ghi chú trong sách',
                            color: fg,
                            icon: Badge(
                              isLabelVisible: _anns.isNotEmpty,
                              label: Text('${_anns.length}'),
                              child: const Icon(Icons.edit_note),
                            ),
                            onPressed: () => _openNavigator(2),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : null,
        );
      },
    );
  }
}

class _ParagraphView extends StatefulWidget {
  const _ParagraphView({
    super.key,
    required this.index,
    required this.paragraph,
    required this.annotations,
    required this.bookmarked,
    required this.style,
    required this.theme,
    required this.onToggleChrome,
    required this.onHighlight,
    this.start = 0,
    this.end,
  });

  /// Chỉ vẽ ký tự [start, end) của đoạn (chế độ lật trang cắt đoạn dài qua nhiều trang).
  final int start;
  final int? end;
  final int index;
  final TextParagraph paragraph;
  final List<Annotation> annotations;
  final bool bookmarked;
  final TextStyle style;
  final ReaderTheme theme;
  final VoidCallback onToggleChrome;
  final void Function(TextSelection selection, bool withNote) onHighlight;

  @override
  State<_ParagraphView> createState() => _ParagraphViewState();
}

class _ParagraphViewState extends State<_ParagraphView> {
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    super.dispose();
  }

  TextSpan _buildSpan(TextStyle base) {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
    final from = widget.start;
    final to = widget.end ?? widget.paragraph.text.length;
    final text = widget.paragraph.text.substring(from, to);
    final hl = widget.annotations.where((a) => a.hasRange && a.end! > from && a.start! < to).toList()
      ..sort((a, b) => a.start!.compareTo(b.start!));
    if (hl.isEmpty) return TextSpan(text: text, style: base);
    final dark = widget.theme == ReaderTheme.dark;
    final children = <TextSpan>[];
    var pos = 0;
    for (final a in hl) {
      final s = (a.start! - from).clamp(pos, text.length);
      final e = (a.end! - from).clamp(s, text.length);
      if (s > pos) children.add(TextSpan(text: text.substring(pos, s)));
      if (e > s) {
        final rec = TapGestureRecognizer()..onTap = () => showAnnotationActions(context, a);
        _recognizers.add(rec);
        children.add(
          TextSpan(
            text: text.substring(s, e),
            recognizer: rec,
            style: TextStyle(
              backgroundColor: Color(a.color).withValues(alpha: dark ? 0.45 : 0.55),
              color: dark ? Colors.white : null,
              decoration: a.note.isNotEmpty ? TextDecoration.underline : null,
              decorationStyle: TextDecorationStyle.dotted,
              decorationThickness: 2,
            ),
          ),
        );
      }
      pos = e;
    }
    if (pos < text.length) children.add(TextSpan(text: text.substring(pos)));
    return TextSpan(style: base, children: children);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.paragraph;
    final base = p.heading == 0
        ? widget.style
        : widget.style.copyWith(
            fontSize:
                widget.style.fontSize! *
                (p.heading == 1
                    ? 1.5
                    : p.heading == 2
                    ? 1.3
                    : 1.12),
            fontWeight: FontWeight.w700,
            height: 1.3,
          );
    final from = widget.start;
    final isEnd = (widget.end ?? p.text.length) >= p.text.length;
    final notes = isEnd
        ? widget.annotations.where((a) => !a.hasRange && a.kind == AnnotationKind.note).toList()
        : const <Annotation>[];
    TextSelection shift(TextSelection sel) => TextSelection(baseOffset: sel.start + from, extentOffset: sel.end + from);
    final selectable = SelectableText.rich(
      _buildSpan(base),
      textAlign: p.heading == 0 ? TextAlign.justify : TextAlign.start,
      onTap: widget.onToggleChrome,
      contextMenuBuilder: (context, editable) {
        final sel = editable.textEditingValue.selection;
        final items = <ContextMenuButtonItem>[
          if (!sel.isCollapsed) ...[
            ContextMenuButtonItem(
              label: 'Bôi dòng',
              onPressed: () {
                editable.hideToolbar();
                widget.onHighlight(shift(sel), false);
                editable.userUpdateTextEditingValue(
                  editable.textEditingValue.copyWith(selection: TextSelection.collapsed(offset: sel.end)),
                  SelectionChangedCause.toolbar,
                );
              },
            ),
            ContextMenuButtonItem(
              label: 'Ghi chú',
              onPressed: () {
                editable.hideToolbar();
                widget.onHighlight(shift(sel), true);
              },
            ),
          ],
          ...editable.contextMenuButtonItems,
        ];
        return AdaptiveTextSelectionToolbar.buttonItems(anchors: editable.contextMenuAnchors, buttonItems: items);
      },
    );
    return Padding(
      padding: EdgeInsets.only(
        top: p.heading > 0 && from == 0 ? widget.style.fontSize! * 1.2 : 0,
        bottom: isEnd ? widget.style.fontSize! * 0.7 : 0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.bookmarked && from == 0)
            Align(
              alignment: Alignment.centerRight,
              child: Icon(Icons.bookmark, color: Colors.redAccent, size: widget.style.fontSize),
            ),
          selectable,
          for (final n in notes)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Material(
                color: Color(n.color).withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(8),
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => showAnnotationActions(context, n),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.sticky_note_2_outlined, size: 18, color: widget.style.color),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(n.note, style: noteTextStyle(widget.style.fontSize!, color: widget.style.color)),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Ô tròn chọn màu chữ: chữ "Aa" màu đó trên nền đang dùng.
class _ColorDot extends StatelessWidget {
  const _ColorDot({
    required this.color,
    required this.background,
    required this.selected,
    required this.onTap,
    this.label,
  });

  final Color color;
  final Color background;
  final bool selected;
  final VoidCallback onTap;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: label ?? 'Màu chữ',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: background,
            shape: BoxShape.circle,
            border: Border.all(color: selected ? scheme.primary : scheme.outlineVariant, width: selected ? 3 : 1),
          ),
          child: Text(
            label == null ? 'Aa' : 'Tự\nđộng',
            textAlign: TextAlign.center,
            style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: label == null ? 15 : 10, height: 1.1),
          ),
        ),
      ),
    );
  }
}
