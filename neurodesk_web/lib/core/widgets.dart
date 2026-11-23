import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../app/theme.dart';
import 'api.dart';

bool isMobile(BuildContext c) => MediaQuery.sizeOf(c).width < 720;
bool isNarrow(BuildContext c) => MediaQuery.sizeOf(c).width < 1040;

String money(num? cents, [String currency = 'USD']) {
  final v = (cents ?? 0) / 100;
  final f = NumberFormat.currency(symbol: currency == 'USD' ? '\$' : '$currency ', decimalDigits: v == v.roundToDouble() ? 0 : 2);
  return f.format(v);
}

String fmtDate(Object? iso, {bool time = false}) {
  if (iso == null) return '—';
  final d = DateTime.tryParse('$iso')?.toLocal();
  if (d == null) return '—';
  return DateFormat(time ? 'd MMM y, HH:mm' : 'd MMM y').format(d);
}

String titleCase(String s) => s.replaceAll('_', ' ').split(' ').map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}').join(' ');

void toast(BuildContext context, String message, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Row(children: [Icon(error ? Icons.error_outline : Icons.check_circle_outline, color: error ? C.error : C.success, size: 20), const SizedBox(width: 10), Expanded(child: Text(message))]),
      duration: const Duration(seconds: 4)));
}

Future<bool> confirm(BuildContext context, String title, String message, {String action = 'Confirm', bool danger = false}) async {
  final r = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
            title: Text(title),
            content: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420), child: Text(message, style: const TextStyle(color: C.subtle))),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
              FilledButton(style: danger ? FilledButton.styleFrom(backgroundColor: C.error) : null, onPressed: () => Navigator.pop(c, true), child: Text(action)),
            ],
          ));
  return r ?? false;
}

/// Asks for a reason (rejections, suspensions, extensions) and returns it, or null when cancelled.
Future<String?> askReason(BuildContext context, String title, {String hint = 'Reason', bool danger = false, String action = 'Continue'}) async {
  final ctl = TextEditingController();
  final r = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
            title: Text(title),
            content: SizedBox(width: 420, child: TextField(controller: ctl, autofocus: true, maxLines: 3, decoration: InputDecoration(hintText: hint))),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
              FilledButton(style: danger ? FilledButton.styleFrom(backgroundColor: C.error) : null, onPressed: () => Navigator.pop(c, ctl.text.trim()), child: Text(action)),
            ],
          ));
  return r;
}

class PickedFile {
  final Uint8List bytes;
  final String name;
  PickedFile(this.bytes, this.name);
}

Future<PickedFile?> pickImage() async {
  final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['png', 'jpg', 'jpeg'], withData: true);
  final f = r?.files.single;
  if (f == null || f.bytes == null) return null;
  return PickedFile(f.bytes!, f.name);
}

class PageContainer extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  final bool scroll;
  const PageContainer({super.key, required this.child, this.maxWidth = 1100, this.scroll = true});

  @override
  Widget build(BuildContext context) {
    final pad = isMobile(context) ? 16.0 : 28.0;
    final body = Align(alignment: Alignment.topCenter, child: ConstrainedBox(constraints: BoxConstraints(maxWidth: maxWidth), child: Padding(padding: EdgeInsets.all(pad), child: child)));
    return scroll ? SingleChildScrollView(child: body) : body;
  }
}

class PageTitle extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  const PageTitle(this.title, {super.key, this.subtitle, this.actions = const []});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, alignment: WrapAlignment.spaceBetween, children: [
          Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(title, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
            if (subtitle != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(subtitle!, style: const TextStyle(color: C.subtle))),
          ]),
          if (actions.isNotEmpty) Wrap(spacing: 8, runSpacing: 8, children: actions),
        ]),
      );
}

class Breadcrumbs extends StatelessWidget {
  final List<(String, VoidCallback?)> items;
  const Breadcrumbs(this.items, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
          for (var i = 0; i < items.length; i++) ...[
            InkWell(onTap: items[i].$2, child: Text(items[i].$1, style: TextStyle(color: items[i].$2 == null ? C.text : C.light, fontSize: 13))),
            if (i < items.length - 1) const Padding(padding: EdgeInsets.symmetric(horizontal: 6), child: Icon(Icons.chevron_right, size: 16, color: C.subtle)),
          ]
        ]),
      );
}

class DashCard extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  final String? title;
  final Widget? trailing;
  const DashCard({super.key, required this.child, this.padding = const EdgeInsets.all(18), this.title, this.trailing});

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: padding,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (title != null)
              Padding(padding: const EdgeInsets.only(bottom: 12), child: Row(children: [Expanded(child: Text(title!, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16))), if (trailing != null) trailing!])),
            child,
          ]),
        ),
      );
}

class StatCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final String? hint;
  final Color? color;
  const StatCard({super.key, required this.label, required this.value, required this.icon, this.hint, this.color});

  @override
  Widget build(BuildContext context) => DashCard(
        child: Row(children: [
          Container(width: 44, height: 44, decoration: BoxDecoration(color: (color ?? C.primary).withValues(alpha: 0.18), borderRadius: BorderRadius.circular(12)), child: Icon(icon, color: color ?? C.light)),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(value, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
            Text(label, style: const TextStyle(color: C.subtle, fontSize: 13)),
            if (hint != null) Text(hint!, style: const TextStyle(color: C.subtle, fontSize: 11)),
          ])),
        ]),
      );
}

class StatGrid extends StatelessWidget {
  final List<Widget> children;
  const StatGrid(this.children, {super.key});

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (c, box) {
        final cols = box.maxWidth > 900 ? 4 : box.maxWidth > 560 ? 2 : 1;
        final w = (box.maxWidth - (cols - 1) * 14) / cols;
        return Wrap(spacing: 14, runSpacing: 14, children: [for (final ch in children) SizedBox(width: w, child: ch)]);
      });
}

const _badgeColors = {
  'active': C.success, 'approved': C.success, 'paid': C.success, 'resolved': C.success, 'online': C.success, 'published': C.success, 'trialing': C.light,
  'pending': C.warning, 'open': C.warning, 'waiting_user': C.warning, 'waiting_support': C.warning, 'in_progress': C.light, 'connecting': C.warning, 'draft': C.warning, 'past_due': C.warning,
  'rejected': C.error, 'cancelled': C.error, 'expired': C.error, 'suspended': C.error, 'revoked': C.error, 'failed': C.error, 'urgent': C.error, 'high': C.warning,
};

class StatusBadge extends StatelessWidget {
  final String status;
  final String? label;
  const StatusBadge(this.status, {super.key, this.label});

  @override
  Widget build(BuildContext context) {
    final c = _badgeColors[status.toLowerCase()] ?? C.subtle;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(20), border: Border.all(color: c.withValues(alpha: 0.5))),
      child: Text(label ?? titleCase(status), style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w600)),
    );
  }
}

class UserAvatar extends StatelessWidget {
  final String name;
  final double size;
  const UserAvatar(this.name, {super.key, this.size = 36});

  @override
  Widget build(BuildContext context) => Container(
        width: size, height: size, alignment: Alignment.center,
        decoration: const BoxDecoration(gradient: C.gradient, shape: BoxShape.circle),
        child: Text(name.isEmpty ? '?' : name.trim()[0].toUpperCase(), style: TextStyle(fontWeight: FontWeight.w700, fontSize: size * 0.42, color: Colors.white)),
      );
}

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;
  const EmptyState({super.key, required this.icon, required this.title, this.message, this.action});

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 44, color: C.subtle),
            const SizedBox(height: 12),
            Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700), textAlign: TextAlign.center),
            if (message != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(message!, style: const TextStyle(color: C.subtle), textAlign: TextAlign.center)),
            if (action != null) Padding(padding: const EdgeInsets.only(top: 16), child: action),
          ]),
        ),
      );
}

class ErrorState extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;
  const ErrorState(this.message, {super.key, this.onRetry});

  @override
  Widget build(BuildContext context) => EmptyState(
      icon: Icons.cloud_off_outlined, title: 'Could not load this', message: message,
      action: onRetry == null ? null : OutlinedButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh), label: const Text('Try again')));
}

class LoadingSkeleton extends StatefulWidget {
  final int rows;
  const LoadingSkeleton({super.key, this.rows = 4});
  @override
  State<LoadingSkeleton> createState() => _LoadingSkeletonState();
}

class _LoadingSkeletonState extends State<LoadingSkeleton> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (c, _) => Column(children: [
          for (var i = 0; i < widget.rows; i++)
            Container(height: 64, margin: const EdgeInsets.only(bottom: 12), decoration: BoxDecoration(color: Color.lerp(C.surface, C.fill, _c.value), borderRadius: BorderRadius.circular(14))),
        ]),
      );
}

/// Loads data once (and again on [reload]); shows a skeleton, an error with retry, or the content. The builder gets a reload callback.
class AsyncView<T> extends StatefulWidget {
  final Future<T> Function() load;
  final Widget Function(BuildContext, T, VoidCallback reload) builder;
  final int skeletonRows;
  const AsyncView({super.key, required this.load, required this.builder, this.skeletonRows = 4});
  @override
  State<AsyncView<T>> createState() => _AsyncViewState<T>();
}

class _AsyncViewState<T> extends State<AsyncView<T>> {
  late Future<T> _f = widget.load();
  void _reload() => setState(() => _f = widget.load());

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
        future: _f,
        builder: (c, s) {
          if (s.connectionState != ConnectionState.done) return LoadingSkeleton(rows: widget.skeletonRows);
          if (s.hasError) return ErrorState('${s.error}', onRetry: _reload);
          return widget.builder(c, s.data as T, _reload);
        },
      );
}

class SearchField extends StatefulWidget {
  final String hint;
  final ValueChanged<String> onSearch;
  final double width;
  const SearchField({super.key, required this.onSearch, this.hint = 'Search', this.width = 280});
  @override
  State<SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<SearchField> {
  final _c = TextEditingController();
  @override
  Widget build(BuildContext context) => SizedBox(
        width: widget.width,
        child: TextField(
          controller: _c, onSubmitted: widget.onSearch, textInputAction: TextInputAction.search,
          decoration: InputDecoration(hintText: widget.hint, isDense: true, prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: IconButton(icon: const Icon(Icons.close, size: 18), tooltip: 'Clear', onPressed: () { _c.clear(); widget.onSearch(''); })),
        ),
      );
}

class FilterDropdown extends StatelessWidget {
  final String label;
  final String? value;
  final List<String> options;
  final ValueChanged<String?> onChanged;
  const FilterDropdown({super.key, required this.label, required this.value, required this.options, required this.onChanged});

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 190,
        child: DropdownButtonFormField<String?>(
          initialValue: value, isDense: true, isExpanded: true, dropdownColor: C.fill,
          decoration: InputDecoration(labelText: label, isDense: true),
          items: [DropdownMenuItem<String?>(value: null, child: Text('All', style: const TextStyle(color: C.subtle))), for (final o in options) DropdownMenuItem(value: o, child: Text(titleCase(o)))],
          onChanged: onChanged,
        ),
      );
}

class PaginationControls extends StatelessWidget {
  final int page;
  final int total;
  final int pageSize;
  final ValueChanged<int> onPage;
  const PaginationControls({super.key, required this.page, required this.total, required this.pageSize, required this.onPage});

  @override
  Widget build(BuildContext context) {
    final pages = (total / pageSize).ceil().clamp(1, 1 << 30);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        Text('$total total', style: const TextStyle(color: C.subtle, fontSize: 13)),
        const SizedBox(width: 12),
        IconButton(tooltip: 'Previous page', onPressed: page > 1 ? () => onPage(page - 1) : null, icon: const Icon(Icons.chevron_left)),
        Text('$page / $pages'),
        IconButton(tooltip: 'Next page', onPressed: page < pages ? () => onPage(page + 1) : null, icon: const Icon(Icons.chevron_right)),
      ]),
    );
  }
}

/// A table on wide screens, one card per row on narrow ones (never scrolls the page sideways).
class AppTable extends StatelessWidget {
  final List<String> columns;
  final List<List<Widget>> rows;
  final void Function(int index)? onTap;
  final List<double>? flex;
  const AppTable({super.key, required this.columns, required this.rows, this.onTap, this.flex});

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return const SizedBox.shrink();
    final f = flex ?? List.filled(columns.length, 1.0);
    if (isMobile(context)) {
      return Column(children: [
        for (var i = 0; i < rows.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Card(
              child: InkWell(
                borderRadius: BorderRadius.circular(16), onTap: onTap == null ? null : () => onTap!(i),
                child: Padding(padding: const EdgeInsets.all(14), child: Column(children: [
                  for (var j = 0; j < columns.length; j++)
                    Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(width: 96, child: Text(columns[j], style: const TextStyle(color: C.subtle, fontSize: 12))),
                      Expanded(child: Align(alignment: Alignment.centerLeft, child: rows[i][j])),
                    ])),
                ])),
              ),
            ),
          ),
      ]);
    }
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        Container(color: C.fill, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12), child: Row(children: [
          for (var j = 0; j < columns.length; j++) Expanded(flex: (f[j] * 10).round(), child: Text(columns[j], style: const TextStyle(color: C.subtle, fontSize: 12, fontWeight: FontWeight.w700))),
        ])),
        for (var i = 0; i < rows.length; i++) ...[
          InkWell(
            onTap: onTap == null ? null : () => onTap!(i),
            child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12), child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              for (var j = 0; j < columns.length; j++) Expanded(flex: (f[j] * 10).round(), child: Align(alignment: Alignment.centerLeft, child: rows[i][j])),
            ])),
          ),
          if (i < rows.length - 1) const Divider(),
        ],
      ]),
    );
  }
}

Widget cellText(String? s, {bool subtle = false, int lines = 2}) => Text(s ?? '—', maxLines: lines, overflow: TextOverflow.ellipsis, style: TextStyle(color: subtle ? C.subtle : C.text, fontSize: 13));

class MarkdownView extends StatelessWidget {
  final String data;
  const MarkdownView(this.data, {super.key});
  @override
  Widget build(BuildContext context) => MarkdownBody(
        data: data,
        styleSheet: MarkdownStyleSheet(
          p: const TextStyle(color: C.text, height: 1.6, fontSize: 15),
          h1: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800), h2: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700), h3: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          listBullet: const TextStyle(color: C.light), a: const TextStyle(color: C.light),
          code: const TextStyle(backgroundColor: C.fill, color: C.light), blockSpacing: 14,
        ),
      );
}

/// A picture that needs the bearer token (receipts, ticket screenshots): fetched with it and shown from memory.
class AuthImage extends ConsumerWidget {
  final String path;
  final double? height;
  const AuthImage(this.path, {super.key, this.height});

  @override
  Widget build(BuildContext context, WidgetRef ref) => FutureBuilder<Uint8List>(
        future: ref.read(apiProvider).bytes(path),
        builder: (c, s) {
          if (s.connectionState != ConnectionState.done) return SizedBox(height: height ?? 120, child: const Center(child: CircularProgressIndicator(strokeWidth: 2)));
          if (s.hasError || (s.data?.isEmpty ?? true)) return const Text('Picture not available', style: TextStyle(color: C.subtle));
          return GestureDetector(
            onTap: () => showDialog(context: c, builder: (_) => Dialog(backgroundColor: Colors.black, child: InteractiveViewer(child: Image.memory(s.data!)))),
            child: ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.memory(s.data!, height: height, fit: BoxFit.contain)),
          );
        },
      );
}

/// Simple labelled bars for the admin charts (real numbers only).
class BarChart extends StatelessWidget {
  final List<dynamic> data;
  final String Function(num)? fmt;
  const BarChart(this.data, {super.key, this.fmt});

  @override
  Widget build(BuildContext context) {
    if (data.isEmpty || data.every((d) => (d['value'] as num) == 0)) return const Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Text('No data yet', style: TextStyle(color: C.subtle)));
    final max = data.map((d) => d['value'] as num).reduce((a, b) => a > b ? a : b);
    return Column(children: [
      for (final d in data)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            SizedBox(width: 92, child: Text('${d['label']}', style: const TextStyle(color: C.subtle, fontSize: 12), overflow: TextOverflow.ellipsis)),
            Expanded(child: LayoutBuilder(builder: (c, box) => Stack(children: [
              Container(height: 14, decoration: BoxDecoration(color: C.fill, borderRadius: BorderRadius.circular(7))),
              Container(height: 14, width: box.maxWidth * ((d['value'] as num) / (max == 0 ? 1 : max)), decoration: BoxDecoration(gradient: C.gradient, borderRadius: BorderRadius.circular(7))),
            ]))),
            SizedBox(width: 70, child: Text(fmt != null ? fmt!(d['value'] as num) : '${d['value']}', textAlign: TextAlign.right, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600))),
          ]),
        ),
    ]);
  }
}
