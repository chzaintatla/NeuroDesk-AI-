import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:gal/gal.dart';
import 'package:open_filex/open_filex.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/files/office_text.dart';
import 'package:neurodesk/core/i18n.dart';

enum FileKind { pdf, image, text, docx, xlsx, pptx, other }

const _imageExt = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'};
const _textExt = {'txt', 'md', 'log', 'csv', 'json', 'xml', 'html', 'htm', 'yaml', 'yml', 'ini', 'cfg', 'py', 'js', 'dart', 'java', 'sql', 'css', 'bat', 'ps1', 'sh', 'rtf'};

FileKind kindOfFile(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  if (ext == 'pdf') return FileKind.pdf;
  if (_imageExt.contains(ext)) return FileKind.image;
  if (_textExt.contains(ext)) return FileKind.text;
  if (ext == 'docx') return FileKind.docx;
  if (ext == 'xlsx') return FileKind.xlsx;
  if (ext == 'pptx') return FileKind.pptx;
  return FileKind.other;
}

IconData iconForFile(String name) {
  switch (kindOfFile(name)) {
    case FileKind.pdf:
      return Icons.picture_as_pdf_outlined;
    case FileKind.image:
      return Icons.image_outlined;
    case FileKind.docx:
      return Icons.description_outlined;
    case FileKind.xlsx:
      return Icons.table_chart_outlined;
    case FileKind.pptx:
      return Icons.slideshow_outlined;
    case FileKind.text:
      return Icons.article_outlined;
    case FileKind.other:
      return Icons.insert_drive_file_outlined;
  }
}

/// Opens a file that is already on the phone, inside the app where possible:
/// PDF and images natively, text and Word / Excel / PowerPoint as a text preview.
/// Anything else (and the "Open with" button) is handed to the system.
class FileViewerScreen extends StatelessWidget {
  final String path;
  final String name;
  const FileViewerScreen({super.key, required this.path, required this.name});

  static const _videoExt = {'mp4', 'mov', 'mkv', 'avi', '3gp', 'webm', 'm4v'};

  bool get _isVideo => _videoExt.contains(name.contains('.') ? name.split('.').last.toLowerCase() : '');

  /// Photos and videos go to the gallery (a "NeuroDesk" album); anything else is saved where the user picks.
  Future<void> _save(BuildContext context) async {
    try {
      if (kindOfFile(name) == FileKind.image || _isVideo) {
        if (!await Gal.hasAccess(toAlbum: true) && !await Gal.requestAccess(toAlbum: true)) {
          if (context.mounted) showStatusSnackBar(context, tr('Allow NeuroDesk to add photos to your gallery, then try again.'), kind: StatusKind.failed);
          return;
        }
        _isVideo ? await Gal.putVideo(path, album: 'NeuroDesk') : await Gal.putImage(path, album: 'NeuroDesk');
        if (context.mounted) showStatusSnackBar(context, tr('Saved to your gallery, in the NeuroDesk album.'));
      } else {
        final saved = await FlutterFileDialog.saveFile(params: SaveFileDialogParams(sourceFilePath: path, fileName: name));
        if (saved != null && context.mounted) showStatusSnackBar(context, 'Saved $name.');
      }
    } on GalException catch (e) {
      if (context.mounted) showStatusSnackBar(context, e.type.message, kind: StatusKind.failed);
    } catch (_) {
      if (context.mounted) showStatusSnackBar(context, tr('Could not save the file.'), kind: StatusKind.failed);
    }
  }

  Future<void> _openExternally(BuildContext context) async {
    final r = await OpenFilex.open(path);
    if (r.type != ResultType.done && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr(r.type == ResultType.noAppToOpen ? 'No app on this phone can open this file type.' : 'Could not open the file.'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final kind = kindOfFile(name);
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        title: Text(tr(name), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16)),
        actions: [
          Builder(
            builder: (context) => IconButton(
              tooltip: kindOfFile(name) == FileKind.image || _isVideo ? 'Save to gallery' : 'Save to phone',
              icon: Icon(kindOfFile(name) == FileKind.image || _isVideo ? Icons.add_photo_alternate_outlined : Icons.download_outlined),
              onPressed: () => _save(context),
            ),
          ),
          IconButton(tooltip: tr('Open with another app'), icon: const Icon(Icons.open_in_new), onPressed: () => _openExternally(context)),
        ],
      ),
      body: SafeArea(child: _body(context, kind)),
    );
  }

  Widget _body(BuildContext context, FileKind kind) {
    switch (kind) {
      case FileKind.pdf:
        return PdfViewer.file(path, params: const PdfViewerParams(backgroundColor: Color(0xFFE5E7EB)));
      case FileKind.image:
        return InteractiveViewer(maxScale: 6, child: Center(child: Image.file(File(path), errorBuilder: (_, __, ___) => const _Notice('This image could not be displayed.'))));
      case FileKind.text:
        return _Loader<String>(load: () async => File(path).readAsString(), builder: (t) => _TextBody(t));
      case FileKind.docx:
        return _Loader<List<String>>(
          load: () async => docxParagraphs(await File(path).readAsBytes()),
          builder: (ps) => ps.isEmpty ? const _Notice('This document has no text.') : _TextBody(ps.join('\n\n'), note: 'Text preview. Tap the top-right button to open the full document in another app.'),
        );
      case FileKind.pptx:
        return _Loader<List<String>>(
          load: () async => pptxSlides(await File(path).readAsBytes()),
          builder: (slides) => ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: slides.length,
            itemBuilder: (_, i) => Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppTheme.border)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Slide ${i + 1}', style: const TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.w700, fontSize: 12)),
                const SizedBox(height: 8),
                SelectableText(slides[i].isEmpty ? '(no text)' : slides[i], style: const TextStyle(fontSize: 15, height: 1.5)),
              ]),
            ),
          ),
        );
      case FileKind.xlsx:
        return _Loader<List<List<String>>>(
          load: () async => xlsxRows(await File(path).readAsBytes()),
          builder: (rows) => rows.isEmpty
              ? const _Notice('This sheet is empty.')
              : SingleChildScrollView(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.all(12),
                    child: Table(
                      defaultColumnWidth: const IntrinsicColumnWidth(),
                      border: TableBorder.all(color: AppTheme.border),
                      children: [
                        for (var r = 0; r < rows.length; r++)
                          TableRow(
                            decoration: BoxDecoration(color: r == 0 ? AppTheme.tint : AppTheme.surface),
                            children: [
                              for (final cell in rows[r])
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(maxWidth: 220),
                                    child: Text(tr(cell), style: TextStyle(fontSize: 13, fontWeight: r == 0 ? FontWeight.w700 : FontWeight.w400)),
                                  ),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
        );
      case FileKind.other:
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(iconForFile(name), size: 64, color: AppTheme.primaryBlue),
              const SizedBox(height: 16),
              Text(tr(name), textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Text(tr('This file type cannot be previewed inside the app.'), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight)),
              const SizedBox(height: 24),
              SizedBox(width: double.infinity, child: ElevatedButton.icon(icon: const Icon(Icons.open_in_new), label: Text(tr('Open with another app')), onPressed: () => _openExternally(context))),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  icon: Icon(_isVideo ? Icons.add_photo_alternate_outlined : Icons.download_outlined),
                  label: Text(tr(_isVideo ? 'Save to gallery' : 'Save to phone')),
                  onPressed: () => _save(context),
                ),
              ),
            ]),
          ),
        );
    }
  }
}

class _Loader<T> extends StatefulWidget {
  final Future<T> Function() load;
  final Widget Function(T) builder;
  const _Loader({required this.load, required this.builder});

  @override
  State<_Loader<T>> createState() => _LoaderState<T>();
}

class _LoaderState<T> extends State<_Loader<T>> {
  late final Future<T> _f = widget.load();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<T>(
      future: _f,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        if (snap.hasError) return const _Notice('This file could not be read. It may be damaged or protected with a password.');
        return AnimatedSwitcher(duration: const Duration(milliseconds: 250), child: widget.builder(snap.data as T));
      },
    );
  }
}

class _TextBody extends StatelessWidget {
  final String text;
  final String? note;
  const _TextBody(this.text, {this.note});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (note != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: AppTheme.tint, borderRadius: BorderRadius.circular(12)),
            child: Text(tr(note!), style: const TextStyle(fontSize: 12, color: AppTheme.primaryBlue)),
          ),
        SelectableText(text.length > 200000 ? '${text.substring(0, 200000)}\n\n… (preview shortened)' : text, style: const TextStyle(fontSize: 15, height: 1.55)),
        const SizedBox(height: 24),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            icon: const Icon(Icons.copy, size: 16),
            label: Text(tr('Copy text')),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Copied'))));
            },
          ),
        ),
      ],
    );
  }
}

class _Notice extends StatelessWidget {
  final String message;
  const _Notice(this.message);

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(padding: const EdgeInsets.all(32), child: Text(tr(message), textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.textLight, fontSize: 15))),
      );
}
