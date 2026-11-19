import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/widgets/permission_actions.dart';
import 'package:neurodesk/features/dashboard/viewmodels/notifications_viewmodel.dart';
import 'package:neurodesk/features/files/file_viewer_screen.dart';
import 'package:neurodesk/features/files/office_text.dart';
import 'package:neurodesk/features/dashboard/views/qr_scanner_screen.dart';

Uint8List zipOf(Map<String, String> files) {
  final a = Archive();
  files.forEach((name, body) => a.addFile(ArchiveFile.bytes(name, utf8.encode(body))));
  return Uint8List.fromList(ZipEncoder().encode(a));
}

void main() {
  group('Office previews', () {
    test('docx: paragraphs, tabs, entities, empty paragraphs dropped', () {
      final bytes = zipOf({
        'word/document.xml': '<w:document><w:body>'
            '<w:p><w:r><w:t>Zain Ul Abidin</w:t></w:r></w:p>'
            '<w:p><w:r><w:t xml:space="preserve">R&amp;D </w:t></w:r><w:r><w:tab/><w:t>Engineer</w:t></w:r></w:p>'
            '<w:p></w:p></w:body></w:document>',
      });
      expect(docxParagraphs(bytes), ['Zain Ul Abidin', 'R&D \tEngineer']);
    });

    test('a zip that is not a Word file is rejected, not shown as blank', () {
      expect(() => docxParagraphs(zipOf({'x.txt': 'hi'})), throwsFormatException);
    });

    test('pptx: slides in numeric order', () {
      final bytes = zipOf({
        'ppt/slides/slide10.xml': '<p><a:p><a:t>Ten</a:t></a:p></p>',
        'ppt/slides/slide2.xml': '<p><a:p><a:t>Two</a:t></a:p><a:p><a:t>Line</a:t><a:t> two</a:t></a:p></p>',
        'ppt/slides/slide1.xml': '<p><a:p><a:t>One</a:t></a:p></p>',
      });
      expect(pptxSlides(bytes), ['One', 'Two\nLine two', 'Ten']);
    });

    test('xlsx: shared strings, numbers, gaps and column letters', () {
      final bytes = zipOf({
        'xl/sharedStrings.xml': '<sst><si><t>Name</t></si><si><t>Qty</t></si><si><t>Pens &amp; ink</t></si></sst>',
        'xl/worksheets/sheet1.xml': '<worksheet><sheetData>'
            '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="s"><v>1</v></c></row>'
            '<row r="2"><c r="A2" t="s"><v>2</v></c><c r="C2"><v>12</v></c></row>'
            '</sheetData></worksheet>',
      });
      expect(xlsxRows(bytes), [
        ['Name', '', 'Qty'],
        ['Pens & ink', '', '12'],
      ]);
    });
  });

  group('pairing code', () {
    test('the desktop app code (one-time, v2) is accepted', () {
      final c = parsePairingCode('{"v":2,"server_url":"https://neurodeskai-backend.onrender.com","pairing_id":"abc","code":"xyz"}');
      expect(c?.pairingId, 'abc');
      expect(c?.code, 'xyz');
      expect(c?.serverUrl, startsWith('https://'));
    });

    test('a typed short code is read however it is typed', () {
      expect(normalizeShortCode('k7p4-9qxm'), 'K7P49QXM');
      expect(normalizeShortCode(' K7P4 9QXM '), 'K7P49QXM');
      expect(normalizeShortCode('k7p4'), hasLength(4));
    });

    test('old codes and anything else are rejected', () {
      for (final raw in [
        '{"server_url":"https://x","device_id":7}',
        '{"v":2,"server_url":"https://x","pairing_id":"a"}',
        '{"v":2,"server_url":"ftp://x","pairing_id":"a","code":"b"}',
        '12345', 'https://example.com', 'not json', '[]', '',
      ]) {
        expect(parsePairingCode(raw), isNull, reason: raw);
      }
      expect(isLegacyPairingCode('{"server_url":"https://x","device_id":7}'), isTrue);
    });
  });

  group('file kinds', () {
    test('picked by extension, case-insensitively', () {
      expect(kindOfFile('Zain CV.PDF'), FileKind.pdf);
      expect(kindOfFile('a.docx'), FileKind.docx);
      expect(kindOfFile('photo.JPG'), FileKind.image);
      expect(kindOfFile('data.csv'), FileKind.text);
      expect(kindOfFile('book.xlsx'), FileKind.xlsx);
      expect(kindOfFile('deck.pptx'), FileKind.pptx);
      expect(kindOfFile('setup.exe'), FileKind.other);
      expect(kindOfFile('noextension'), FileKind.other);
    });
  });

  group('notifications', () {
    test('server time without a zone is read as UTC', () {
      final n = NotificationModel.fromJson({'id': 1, 'title': 'Task completed', 'message': 'x', 'is_read': false, 'kind': 'task', 'created_at': '2026-10-06T19:40:26.108409'});
      expect(n.createdAt!.toUtc().hour, 19);
      expect(n.isRead, false);
    });

    test('old rows with nulls still parse', () {
      final n = NotificationModel.fromJson({'id': 2, 'message': null, 'title': null, 'created_at': null, 'is_read': null});
      expect(n.title, 'NeuroDesk');
      expect(n.message, '');
      expect(n.createdAt, isNull);
      expect(n.timeAgo, '');
    });

    test('read flag accepts bool or 0/1', () {
      expect(NotificationModel.fromJson({'id': 1, 'is_read': true}).isRead, true);
      expect(NotificationModel.fromJson({'id': 1, 'is_read': 1}).isRead, true);
      expect(NotificationModel.fromJson({'id': 1, 'is_read': 0}).isRead, false);
    });
  });

  group('approval sheet', () {
    testWidgets('shows the task in full, with three readable full-width answers', (t) async {
      t.view.physicalSize = const Size(385, 750);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      String? result;
      await t.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async => result = await showApprovalSheet(context, task: 'List running apps', category: 'system', risk: 'sensitive'),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      ));
      await t.tap(find.text('go'));
      await t.pumpAndSettle();

      expect(find.text('Allow this task?'), findsOneWidget);
      expect(find.text('List running apps'), findsOneWidget);
      expect(find.text('system'), findsOneWidget);
      expect(find.text('sensitive risk'), findsOneWidget);
      for (final label in ['Allow once', 'Always allow this kind of task', 'Deny']) {
        final box = t.getSize(find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton)).first);
        expect(box.width, greaterThan(300), reason: '$label button should span the sheet');
        expect(t.takeException(), isNull, reason: 'no overflow');
      }

      await t.tap(find.text('Always allow this kind of task'));
      await t.pumpAndSettle();
      expect(result, 'always_allow');
    });
  });
}
