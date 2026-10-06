import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';

/// Reads the text out of Office files (they are zip archives of XML) so they can be previewed inside
/// the app without Word / Excel / PowerPoint installed. This is a text preview, not a layout renderer.

String _xmlDecode(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)))
    .replaceAllMapped(RegExp(r'&#(\d+);'), (m) => String.fromCharCode(int.parse(m[1]!)))
    .replaceAll('&amp;', '&');

String? _entry(Archive zip, String name) {
  final f = zip.findFile(name);
  if (f == null) return null;
  return utf8.decode(f.content as List<int>, allowMalformed: true);
}

/// Text of every `<tag>...</tag>` run in [xml], tabs and line breaks kept, joined without separators.
String _runs(String xml, String tag) {
  final b = StringBuffer();
  final re = RegExp('<$tag(?:\\s[^>]*)?>([^<]*)</$tag>|<w:tab\\s*/>|<w:br\\s*/>');
  for (final m in re.allMatches(xml)) {
    final t = m.group(0)!;
    if (t.startsWith('<w:tab')) {
      b.write('\t');
    } else if (t.startsWith('<w:br')) {
      b.write('\n');
    } else {
      b.write(_xmlDecode(m.group(1) ?? ''));
    }
  }
  return b.toString();
}

/// Word (.docx): one string per paragraph.
List<String> docxParagraphs(Uint8List bytes) {
  final zip = ZipDecoder().decodeBytes(bytes);
  final doc = _entry(zip, 'word/document.xml');
  if (doc == null) throw const FormatException('This is not a Word document.');
  return doc.split('</w:p>').map((p) => _runs(p, 'w:t')).where((p) => p.trim().isNotEmpty).toList();
}

/// PowerPoint (.pptx): the text on each slide, in slide order.
List<String> pptxSlides(Uint8List bytes) {
  final zip = ZipDecoder().decodeBytes(bytes);
  final slides = zip.files.where((f) => RegExp(r'^ppt/slides/slide\d+\.xml$').hasMatch(f.name)).toList()
    ..sort((a, b) => int.parse(RegExp(r'(\d+)\.xml').firstMatch(a.name)![1]!).compareTo(int.parse(RegExp(r'(\d+)\.xml').firstMatch(b.name)![1]!)));
  if (slides.isEmpty) throw const FormatException('This is not a PowerPoint file.');
  return slides.map((s) {
    final xml = utf8.decode(s.content as List<int>, allowMalformed: true);
    return xml
        .split('</a:p>')
        .map((p) => RegExp(r'<a:t(?:\s[^>]*)?>([^<]*)</a:t>').allMatches(p).map((m) => _xmlDecode(m.group(1) ?? '')).join())
        .where((p) => p.trim().isNotEmpty)
        .join('\n');
  }).toList();
}

int _colIndex(String ref) {
  var n = 0;
  for (final c in ref.replaceAll(RegExp(r'[0-9]'), '').codeUnits) {
    n = n * 26 + (c - 64);
  }
  return n - 1;
}

/// Excel (.xlsx): the first sheet as rows of cell text (capped so a huge sheet cannot freeze the phone).
List<List<String>> xlsxRows(Uint8List bytes, {int maxRows = 300, int maxCols = 40}) {
  final zip = ZipDecoder().decodeBytes(bytes);
  final sheet = _entry(zip, 'xl/worksheets/sheet1.xml');
  if (sheet == null) throw const FormatException('This is not an Excel file.');
  final shared = <String>[];
  final ss = _entry(zip, 'xl/sharedStrings.xml');
  if (ss != null) {
    for (final si in RegExp(r'<si>(.*?)</si>', dotAll: true).allMatches(ss)) {
      shared.add(RegExp(r'<t(?:\s[^>]*)?>([^<]*)</t>').allMatches(si.group(1)!).map((m) => _xmlDecode(m.group(1) ?? '')).join());
    }
  }
  final rows = <List<String>>[];
  for (final row in RegExp(r'<row\b[^>]*>(.*?)</row>', dotAll: true).allMatches(sheet)) {
    if (rows.length >= maxRows) break;
    final cells = <String>[];
    for (final c in RegExp(r'<c\b([^>]*?)(?:/>|>(.*?)</c>)', dotAll: true).allMatches(row.group(1)!)) {
      final attrs = c.group(1) ?? '';
      final body = c.group(2) ?? '';
      final ref = RegExp(r'\br="([A-Z]+\d+)"').firstMatch(attrs)?[1];
      final type = RegExp(r'\bt="(\w+)"').firstMatch(attrs)?[1];
      var value = RegExp(r'<v>([^<]*)</v>').firstMatch(body)?[1] ?? '';
      if (type == 's') {
        final idx = int.tryParse(value) ?? -1;
        value = (idx >= 0 && idx < shared.length) ? shared[idx] : '';
      } else if (type == 'inlineStr') {
        value = _xmlDecode(RegExp(r'<t(?:\s[^>]*)?>([^<]*)</t>').firstMatch(body)?[1] ?? '');
      } else {
        value = _xmlDecode(value);
      }
      final col = ref == null ? cells.length : _colIndex(ref);
      if (col >= maxCols) continue;
      while (cells.length <= col) {
        cells.add('');
      }
      cells[col] = value;
    }
    if (cells.any((c) => c.isNotEmpty)) rows.add(cells);
  }
  final width = rows.fold<int>(0, (m, r) => r.length > m ? r.length : m);
  return [for (final r in rows) [...r, ...List.filled(width - r.length, '')]];
}
