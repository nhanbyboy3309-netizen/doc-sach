import 'package:material_ui/material_ui.dart';

import 'text_book.dart';

/// Một đoạn (hoặc một phần của đoạn) nằm trên một trang: ký tự [start, end) của đoạn [para].
class PageSlice {
  const PageSlice(this.para, this.start, this.end);
  final int para;
  final int start;
  final int end;

  @override
  String toString() => 'PageSlice($para, $start, $end)';
}

/// Một trang màn hình khi đọc ở chế độ lật trang.
class TextPage {
  const TextPage(this.slices);
  final List<PageSlice> slices;

  int get firstPara => slices.first.para;
  int get lastPara => slices.last.para;

  /// Đoạn đại diện cho trang để lưu vị trí đọc: đoạn đầu tiên BẮT ĐẦU trên trang này
  /// (mở lại sách sẽ quay về đúng trang), nếu không có thì là đoạn đang dở.
  int get anchorPara => slices.firstWhere((s) => s.start == 0, orElse: () => slices.first).para;
}

/// Kích thước và kiểu chữ để chia trang; phải khớp với cách _ParagraphView vẽ.
class PageLayout {
  const PageLayout({
    required this.style,
    required this.width,
    required this.height,
    this.noteStyle,
    this.textScaler = TextScaler.noScaling,
  });

  /// Kiểu chữ đã gộp với DefaultTextStyle (letterSpacing… phải giống lúc vẽ).
  final TextStyle style;

  /// Kiểu chữ của ô ghi chú (đã gộp với DefaultTextStyle).
  final TextStyle? noteStyle;
  final double width;
  final double height;
  final TextScaler textScaler;

  double get fontSize => style.fontSize ?? 16;

  /// Kiểu chữ của đoạn (tiêu đề to và đậm hơn).
  TextStyle styleFor(TextParagraph p) => p.heading == 0
      ? style
      : style.copyWith(
          fontSize:
              fontSize *
              (p.heading == 1
                  ? 1.5
                  : p.heading == 2
                  ? 1.3
                  : 1.12),
          fontWeight: FontWeight.w700,
          height: 1.3,
        );

  TextAlign alignFor(TextParagraph p) => p.heading == 0 ? TextAlign.justify : TextAlign.start;

  double topGap(TextParagraph p, int start) => p.heading > 0 && start == 0 ? fontSize * 1.2 : 0;
  double bottomGap(TextParagraph p, int end) => end >= p.text.length ? fontSize * 0.7 : 0;
  double get bookmarkHeight => fontSize;

  /// Ô ghi chú (không gắn với đoạn chữ) hiện dưới đoạn: lề trên 6 + đệm 2×10.
  double noteHeight(String note) {
    final tp = TextPainter(
      text: TextSpan(text: note, style: noteStyle ?? noteTextStyle(fontSize)),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
    )..layout(maxWidth: (width - 20 - 18 - 8).clamp(10, double.infinity));
    final h = tp.height;
    tp.dispose();
    return 6 + 20 + (h < 18 ? 18 : h);
  }
}

/// Kiểu chữ của ô ghi chú dưới đoạn (dùng chung cho lúc vẽ và lúc chia trang).
TextStyle noteTextStyle(double fontSize, {Color? color}) =>
    TextStyle(fontSize: fontSize * 0.85, height: 1.4, color: color);

/// Chia sách thành các trang vừa [layout]. Đoạn dài được cắt giữa các trang theo dòng.
/// [notesFor] trả về các ghi chú hiện dưới đoạn, [bookmarked] cho biết đoạn có dấu trang.
List<TextPage> paginate(
  TextBook tb,
  PageLayout layout, {
  List<String> Function(int para)? notesFor,
  bool Function(int para)? bookmarked,
}) {
  final pages = <TextPage>[];
  var slices = <PageSlice>[];
  var used = 0.0;
  // Chừa một chút để sai số làm tròn không làm tràn dòng cuối.
  final avail = layout.height - 2;

  void newPage() {
    if (slices.isNotEmpty) pages.add(TextPage(slices));
    slices = [];
    used = 0;
  }

  for (var i = 0; i < tb.paragraphs.length; i++) {
    final p = tb.paragraphs[i];
    final text = p.text;
    final notes = notesFor?.call(i) ?? const <String>[];
    final notesH = notes.fold<double>(0, (s, n) => s + layout.noteHeight(n));
    final marked = bookmarked?.call(i) ?? false;

    if (text.isEmpty) {
      final h = layout.topGap(p, 0) + layout.bottomGap(p, 0) + notesH + (marked ? layout.bookmarkHeight : 0);
      if (used + h > avail && slices.isNotEmpty) newPage();
      slices.add(PageSlice(i, 0, 0));
      used += h;
      continue;
    }

    var start = 0;
    while (start < text.length) {
      final top = layout.topGap(p, start) + (start == 0 && marked ? layout.bookmarkHeight : 0);
      // Tiêu đề không nằm lẻ loi cuối trang: cần chỗ cho tiêu đề + ít nhất một dòng.
      if (slices.isNotEmpty && used + top + layout.fontSize * 1.5 > avail) {
        newPage();
        continue;
      }
      final tp = TextPainter(
        text: TextSpan(text: text.substring(start), style: layout.styleFor(p)),
        textAlign: layout.alignFor(p),
        textDirection: TextDirection.ltr,
        textScaler: layout.textScaler,
      )..layout(maxWidth: layout.width);
      final rest = text.length - start;
      final whole = top + tp.height + layout.bottomGap(p, text.length) + notesH;
      // Khoảng trống dưới đoạn được phép lấn ra ngoài trang.
      if (used + top + tp.height + notesH <= avail) {
        slices.add(PageSlice(i, start, text.length));
        used += whole;
        tp.dispose();
        break;
      }
      // Lấy số dòng vừa với phần còn lại của trang.
      final lines = tp.computeLineMetrics();
      var h = top;
      var fit = 0;
      for (final l in lines) {
        if (used + h + l.height > avail) break;
        h += l.height;
        fit++;
      }
      if (fit >= lines.length) {
        // Chữ vừa nhưng phần ghi chú phía dưới thì không: đặt cả đoạn sang trang sau,
        // hoặc nếu trang đang trống thì đành để ghi chú tràn.
        if (slices.isNotEmpty) {
          tp.dispose();
          newPage();
          continue;
        }
        slices.add(PageSlice(i, start, text.length));
        used += whole;
        tp.dispose();
        break;
      }
      if (fit == 0) {
        tp.dispose();
        if (slices.isNotEmpty) {
          newPage();
          continue;
        }
        fit = 1; // Dòng cao hơn cả trang: vẫn phải đặt ít nhất một dòng.
      }
      // Vị trí ký tự đầu của dòng đầu tiên không vừa.
      var lineTop = 0.0;
      for (var k = 0; k < fit; k++) {
        lineTop += lines[k].height;
      }
      final pos = tp.getPositionForOffset(Offset(0, lineTop + lines[fit].height / 2));
      var cut = tp.getLineBoundary(pos).start;
      tp.dispose();
      if (cut <= 0 || cut >= rest) cut = rest; // phòng hờ: không cắt được thì lấy cả đoạn
      slices.add(PageSlice(i, start, start + cut));
      start += cut;
      newPage();
    }
  }
  newPage();
  return pages;
}

/// Trang chứa đoạn [para]: ưu tiên trang mà đoạn bắt đầu.
int pageOfParagraph(List<TextPage> pages, int para) {
  if (pages.isEmpty) return 0;
  for (var i = 0; i < pages.length; i++) {
    for (final s in pages[i].slices) {
      if (s.para == para && s.start == 0) return i;
      if (s.para > para) return i;
    }
  }
  return pages.length - 1;
}
