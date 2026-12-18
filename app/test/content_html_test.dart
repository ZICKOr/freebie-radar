import 'package:flutter_test/flutter_test.dart';
import 'package:freebie_radar/content_html.dart';

void main() {
  test('Plain text preserves newlines as-is, not parsed as HTML', () {
    final parsed = ParsedContent.parse('Line 1\nLine 2 &amp; escaped');
    expect(parsed.isHtml, isFalse);
    expect(parsed.blocks, hasLength(1));
    expect(parsed.blocks.single.plainText, 'Line 1\nLine 2 & escaped');
  });

  test('script/style/iframe dropped entirely with contents, tags themselves never appear', () {
    final parsed = ParsedContent.parse(
      '<p>Body</p><script>alert("xss")</script><style>.a{color:red}</style>'
      '<iframe src="https://evil.example"></iframe><p>End</p>',
    );
    final all = parsed.blocks.map((block) => block.plainText).join('\n');
    expect(all, contains('Body'));
    expect(all, contains('End'));
    expect(all, isNot(contains('alert')));
    expect(all, isNot(contains('color:red')));
    expect(all, isNot(contains('evil.example')));
  });

  test('javascript: links rejected: text kept but not clickable', () {
    // Real sources have these remnants (NGA hidden content buttons).
    final parsed = ParsedContent.parse(
      '''<p>Hidden content,<a href='javascript:;' onclick="var s=this.parentNode;" class="showhide-btn">Click to expand</a></p>''',
    );
    final span = parsed.blocks.single.spans.firstWhere((item) => item.text.contains('Click to expand'));
    expect(span.link, isNull);
    expect(parsed.blocks.single.plainText, isNot(contains('javascript')));
    expect(parsed.blocks.single.plainText, isNot(contains('onclick')));
  });

  test('http(s) links kept, mailto allowed, data: rejected', () {
    final parsed = ParsedContent.parse(
      '<a href="https://example.com/a?b=1">Internal</a>'
      '<a href="mailto:hi@example.com">Email</a>'
      '<a href="data:text/html,<script>alert(1)</script>">Bad link</a>',
    );
    final links = parsed.blocks.expand((block) => block.spans).map((span) => span.link).toList();
    expect(links, contains('https://example.com/a?b=1'));
    expect(links, contains('mailto:hi@example.com'));
    expect(links.where((link) => link != null && link.startsWith('data:')), isEmpty);
  });

  test('Bold/italic/monospace are multiple spans in same line, not split into paragraphs', () {
    final parsed = ParsedContent.parse('<p>Normal<b>Bold</b><i>Italic</i><code>Code</code></p>');
    final spans = parsed.blocks.single.spans;
    expect(spans.map((span) => span.text).join(), 'NormalBoldItalicCode');
    expect(spans.firstWhere((span) => span.text == 'Bold').bold, isTrue);
    expect(spans.firstWhere((span) => span.text == 'Italic').italic, isTrue);
    expect(spans.firstWhere((span) => span.text == 'Code').monospace, isTrue);
  });

  test('Nested same-name tags do not prematurely close outer style', () {
    final parsed = ParsedContent.parse('<b><b>Inner</b>Outer</b>');
    expect(parsed.blocks.single.spans.map((span) => span.text).join(), 'InnerOuter');
    expect(parsed.blocks.single.spans.every((span) => span.bold), isTrue);
  });

  test('Lists split by li, ordered lists numbered; <br> becomes newline', () {
    final parsed = ParsedContent.parse('<ul><li>A</li><li>B</li></ul><ol><li>C</li></ol><p>Line 1<br>Line 2</p>');
    final kinds = parsed.blocks.map((block) => block.kind).toList();
    expect(kinds, [
      ContentBlockKind.bullet,
      ContentBlockKind.number,
      ContentBlockKind.paragraph,
    ]);
    expect(parsed.blocks.first.depth, 0);
    expect(parsed.blocks.last.plainText, 'Line 1\nLine 2');
  });

  test('<pre> preserves newlines and whole block is monospace', () {
    final parsed = ParsedContent.parse('<pre>line1\nline2</pre>');
    expect(parsed.blocks.single.kind, ContentBlockKind.code);
    expect(parsed.blocks.single.plainText, 'line1\nline2');
    expect(parsed.blocks.single.spans.single.monospace, isTrue);
  });

  test('Blockquote becomes its own block', () {
    final parsed = ParsedContent.parse('<blockquote>Quoted text</blockquote><p>Body</p>');
    expect(parsed.blocks.map((block) => block.kind), [ContentBlockKind.quote, ContentBlockKind.paragraph]);
    expect(parsed.blocks.first.plainText, 'Quoted text');
  });

  test('Images only accept http(s), and no extra text when src present but no alt', () {
    final httpImage = ParsedContent.parse('<img src="https://img.example/a.png" alt="Image">');
    expect(httpImage.blocks.single.kind, ContentBlockKind.image);
    expect(httpImage.blocks.single.imageUrl, 'https://img.example/a.png');

    final dataImage = ParsedContent.parse('<img src="data:image/png;base64,AAAA">');
    expect(dataImage.blocks, isEmpty);
  });

  test('Entity decoding covers numeric and named entities', () {
    final parsed = ParsedContent.parse('Price &lt; 100 &amp;&amp; &#65;&#x42; &mdash; End');
    expect(parsed.blocks.single.plainText, 'Price < 100 && AB — End');
  });

  test('Stray less-than sign treated as text, not a tag', () {
    final parsed = ParsedContent.parse('Price < 100 yuan, <b>not a tag');
    expect(parsed.blocks.single.plainText, contains('Price < 100 yuan'));
  });

  test('Overly long input truncated, no unbounded growth', () {
    final raw = '<p>${'a' * 20000}</p>';
    final parsed = ParsedContent.parse(raw);
    expect(parsed.blocks.single.plainText.length, lessThanOrEqualTo(8100));
  });
}