import 'dart:convert';

import 'package:doc_sach/services/paginator.dart';
import 'package:doc_sach/services/text_book.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:material_ui/material_ui.dart';

void main() {
  final words = List.generate(400, (i) => 'chữ$i').join(' ');
  final tb = parseTxt(utf8.encode('Chương 1\n\n$words\n\nĐoạn ngắn.\n\nChương 2\n\nKết thúc.'));
  const style = TextStyle(fontSize: 18, height: 1.6);

  double heightOf(PageSlice s, PageLayout layout) {
    final p = tb.paragraphs[s.para];
    final tp = TextPainter(
      text: TextSpan(text: p.text.substring(s.start, s.end), style: layout.styleFor(p)),
      textAlign: layout.alignFor(p),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: layout.width);
    return layout.topGap(p, s.start) + tp.height;
  }

  test('pages cover every character once and each page fits', () {
    const layout = PageLayout(style: style, width: 320, height: 500);
    final pages = paginate(tb, layout);
    expect(pages.length, greaterThan(2));

    final seen = <int, int>{};
    for (final page in pages) {
      var h = 0.0;
      for (final s in page.slices) {
        expect(s.start, seen[s.para] ?? 0, reason: 'slices of a paragraph follow each other');
        seen[s.para] = s.end;
        h += heightOf(s, layout);
      }
      expect(h, lessThanOrEqualTo(layout.height + 1));
    }
    for (var i = 0; i < tb.paragraphs.length; i++) {
      expect(seen[i], tb.paragraphs[i].text.length);
    }
    // Đoạn dài bị cắt qua nhiều trang, cắt ở ranh giới từ.
    final long = tb.paragraphs.indexWhere((p) => p.text.startsWith('chữ0'));
    final cuts = pages.expand((p) => p.slices).where((s) => s.para == long).toList();
    expect(cuts.length, greaterThan(1));
    for (final c in cuts.skip(1)) {
      expect(tb.paragraphs[long].text[c.start - 1], ' ');
    }
  });

  test('finding the page of a paragraph and the saved anchor', () {
    final pages = paginate(tb, const PageLayout(style: style, width: 320, height: 500));
    final last = tb.paragraphs.length - 1;
    final p = pageOfParagraph(pages, last);
    expect(pages[p].slices.any((s) => s.para == last), isTrue);
    for (var i = 0; i < pages.length; i++) {
      expect(pageOfParagraph(pages, pages[i].anchorPara), lessThanOrEqualTo(i));
    }
    expect(pageOfParagraph(pages, 0), 0);
  });

  test('a bigger font gives more pages; notes take room', () {
    final small = paginate(tb, const PageLayout(style: style, width: 320, height: 500));
    final big = paginate(tb, const PageLayout(style: TextStyle(fontSize: 28, height: 1.6), width: 320, height: 500));
    expect(big.length, greaterThan(small.length));
    final withNotes = paginate(
      tb,
      const PageLayout(style: style, width: 320, height: 500),
      notesFor: (i) => ['Ghi chú dài ' * 30],
      bookmarked: (i) => true,
    );
    expect(withNotes.length, greaterThan(small.length));
  });
}
