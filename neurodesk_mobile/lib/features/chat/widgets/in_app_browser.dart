import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:neurodesk/core/i18n.dart';

/// Only web addresses open in the in-app view; anything else (intent:, file:, javascript:, app links) is refused.
bool isOpenableUrl(String url) {
  final u = Uri.tryParse(url.trim());
  return u != null && (u.scheme == 'http' || u.scheme == 'https') && u.host.isNotEmpty;
}

/// "Open here" for a search result: the page inside the app, with back / forward / reload and a way to hand it to the PC instead.
class InAppBrowserSheet extends StatefulWidget {
  const InAppBrowserSheet({super.key, required this.title, required this.url, required this.onOpenOnPc});
  final String title;
  final String url;
  final VoidCallback onOpenOnPc;

  static Future<void> show(BuildContext context, {required String title, required String url, required VoidCallback onOpenOnPc}) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => InAppBrowserSheet(title: title, url: url, onOpenOnPc: onOpenOnPc),
    );
  }

  @override
  State<InAppBrowserSheet> createState() => _InAppBrowserSheetState();
}

class _InAppBrowserSheetState extends State<InAppBrowserSheet> {
  late final WebViewController _controller;
  int _progress = 0;
  bool _failed = false;
  String _current = '';
  bool _canBack = false;
  bool _canForward = false;

  @override
  void initState() {
    super.initState();
    _current = widget.url;
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (r) => isOpenableUrl(r.url) ? NavigationDecision.navigate : NavigationDecision.prevent,
        onProgress: (p) => mounted ? setState(() => _progress = p) : null,
        onPageStarted: (u) => mounted ? setState(() { _current = u; _failed = false; }) : null,
        onPageFinished: (u) async {
          final back = await _controller.canGoBack();
          final fwd = await _controller.canGoForward();
          if (mounted) setState(() { _current = u; _canBack = back; _canForward = fwd; });
        },
        onWebResourceError: (e) {
          if (e.isForMainFrame == true && mounted) setState(() => _failed = true);
        },
      ));
    if (isOpenableUrl(widget.url)) {
      _controller.loadRequest(Uri.parse(widget.url));
    } else {
      _failed = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      height: MediaQuery.sizeOf(context).height * 0.9,
      decoration: BoxDecoration(color: dark ? const Color(0xFF140B33) : Colors.white, borderRadius: const BorderRadius.vertical(top: Radius.circular(20))),
      child: Column(children: [
        Container(margin: const EdgeInsets.only(top: 8, bottom: 4), width: 36, height: 4, decoration: BoxDecoration(color: Colors.grey.withValues(alpha: 0.4), borderRadius: BorderRadius.circular(2))),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                Text(_current, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
              ]),
            ),
            IconButton(key: const ValueKey('web_back'), icon: const Icon(Icons.arrow_back_rounded, size: 20), onPressed: _canBack ? _controller.goBack : null),
            IconButton(key: const ValueKey('web_forward'), icon: const Icon(Icons.arrow_forward_rounded, size: 20), onPressed: _canForward ? _controller.goForward : null),
            IconButton(key: const ValueKey('web_reload'), icon: const Icon(Icons.refresh_rounded, size: 20), onPressed: _controller.reload),
            IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.pop(context)),
          ]),
        ),
        if (_progress < 100 && !_failed) LinearProgressIndicator(value: _progress / 100, minHeight: 2),
        const Divider(height: 1),
        Expanded(
          child: _failed
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.public_off_rounded, size: 48, color: Colors.grey),
                      const SizedBox(height: 12),
                      Text(tr('This page could not be opened here.'), textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 14),
                      Wrap(spacing: 8, children: [
                        OutlinedButton.icon(
                          icon: const Icon(Icons.copy_rounded, size: 16),
                          label: Text(tr('Copy URL')),
                          onPressed: () => Clipboard.setData(ClipboardData(text: widget.url)),
                        ),
                        ElevatedButton.icon(
                          key: const ValueKey('web_open_on_pc'),
                          icon: const Icon(Icons.desktop_windows_rounded, size: 16),
                          label: Text(tr('Open on PC instead')),
                          onPressed: () {
                            Navigator.pop(context);
                            widget.onOpenOnPc();
                          },
                        ),
                      ]),
                    ]),
                  ),
                )
              : WebViewWidget(controller: _controller),
        ),
      ]),
    );
  }
}
