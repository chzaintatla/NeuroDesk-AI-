import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import '../urdu_text.dart';

/// A chat message rendered as Markdown: headings, lists, links, inline code, and code blocks
/// that scroll sideways (long lines never overflow) with a Copy button.
class ChatMarkdown extends StatelessWidget {
  final String text;
  final Color color;
  final String copyLabel;
  final String copiedLabel;
  const ChatMarkdown(this.text, {super.key, required this.color, this.copyLabel = 'Copy', this.copiedLabel = 'Copied'});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final base = urduStyle(text, TextStyle(color: color, fontSize: 14, height: 1.4));
    return Directionality(
      textDirection: directionOf(text) ?? Directionality.of(context), // Urdu / Arabic replies read right to left
      child: MarkdownBody(
      data: text,
      selectable: true,
      softLineBreak: true,
      styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
        p: base,
        listBullet: base,
        code: TextStyle(fontFamily: 'Consolas', fontFamilyFallback: const ['monospace'], fontSize: 13, color: color, backgroundColor: scheme.surfaceContainerHighest),
      ),
      builders: {'pre': _CodeBlock(color: color, copyLabel: copyLabel, copiedLabel: copiedLabel)},
    ));
  }
}

class _CodeBlock extends MarkdownElementBuilder {
  final Color color;
  final String copyLabel;
  final String copiedLabel;
  _CodeBlock({required this.color, required this.copyLabel, required this.copiedLabel});

  @override
  bool isBlockElement() => true;

  @override
  Widget? visitElementAfterWithContext(BuildContext context, md.Element element, TextStyle? preferredStyle, TextStyle? parentStyle) {
    final code = element.textContent.replaceFirst(RegExp(r'\n$'), '');
    final lang = (element.children?.whereType<md.Element>().firstOrNull?.attributes['class'] ?? '').replaceFirst('language-', '');
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 2, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(lang, style: TextStyle(fontSize: 11, color: color.withValues(alpha: 0.6))),
                ),
                _CopyButton(code: code, label: copyLabel, done: copiedLabel, color: color),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: SelectableText(
              code,
              style: TextStyle(fontFamily: 'Consolas', fontFamilyFallback: const ['monospace'], fontSize: 13, color: color),
            ),
          ),
        ],
      ),
    );
  }
}

class _CopyButton extends StatefulWidget {
  final String code, label, done;
  final Color color;
  const _CopyButton({required this.code, required this.label, required this.done, required this.color});
  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  bool _copied = false;
  @override
  Widget build(BuildContext context) => TextButton.icon(
    style: TextButton.styleFrom(visualDensity: VisualDensity.compact, foregroundColor: widget.color),
    onPressed: () async {
      await Clipboard.setData(ClipboardData(text: widget.code));
      if (!mounted) return;
      setState(() => _copied = true);
      Future.delayed(const Duration(seconds: 2), () => mounted ? setState(() => _copied = false) : null);
    },
    icon: Icon(_copied ? Icons.check : Icons.copy, size: 14),
    label: Text(_copied ? widget.done : widget.label, style: const TextStyle(fontSize: 12)),
  );
}
