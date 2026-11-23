import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/api.dart';
import '../../core/widgets.dart';

/// Documentation centre: category sidebar, search, article, outline, previous/next, related articles, helpful feedback.
/// The content comes from the backend (managed in Admin > Documentation), so it changes without a new release.
class DocsPage extends ConsumerStatefulWidget {
  final String? slug;
  const DocsPage({super.key, this.slug});
  @override
  ConsumerState<DocsPage> createState() => _DocsPageState();
}

class _DocsPageState extends ConsumerState<DocsPage> {
  late Future<List> _tree = _load();
  List _results = [];
  String _q = '';

  Future<List> _load() async => await ref.read(apiProvider).get('/portal/docs') as List;

  Future<void> _search(String q) async {
    setState(() => _q = q);
    if (q.trim().length < 2) return setState(() => _results = []);
    try {
      final r = await ref.read(apiProvider).get('/portal/docs/search', q: {'q': q}) as List;
      if (mounted && _q == q) setState(() => _results = r);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List>(
        future: _tree,
        builder: (c, s) {
          if (s.connectionState != ConnectionState.done) return const Padding(padding: EdgeInsets.all(24), child: LoadingSkeleton());
          if (s.hasError) return ErrorState('${s.error}', onRetry: () => setState(() => _tree = _load()));
          final cats = s.data!.cast<Map<String, dynamic>>();
          final flat = [for (final cat in cats) for (final a in (cat['articles'] as List)) {...Map<String, dynamic>.from(a), 'category': cat['name']}];
          final nav = _Nav(cats: cats, current: widget.slug, onSearch: _search, results: _results, searching: _q.trim().length >= 2);
          final body = widget.slug == null ? _Index(cats: cats) : _Article(slug: widget.slug!, flat: flat);
          if (isNarrow(context)) {
            return Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SearchField(hint: 'Search documentation', width: double.infinity, onSearch: _search),
              if (_q.trim().length >= 2) _SearchResults(_results) else ...[
                if (widget.slug != null) TextButton.icon(onPressed: () => context.go('/documentation'), icon: const Icon(Icons.menu_book_outlined, size: 18), label: const Text('All articles')),
                const SizedBox(height: 12),
                body,
              ],
            ]));
          }
          return Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1250), child: Padding(
            padding: const EdgeInsets.all(24),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [SizedBox(width: 260, child: nav), const SizedBox(width: 28), Expanded(child: body)]),
          )));
        },
      );
}

class _Nav extends StatelessWidget {
  final List<Map<String, dynamic>> cats;
  final String? current;
  final ValueChanged<String> onSearch;
  final List results;
  final bool searching;
  const _Nav({required this.cats, required this.current, required this.onSearch, required this.results, required this.searching});

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SearchField(hint: 'Search documentation', width: double.infinity, onSearch: onSearch),
        const SizedBox(height: 14),
        if (searching) _SearchResults(results) else
          for (final cat in cats)
            if ((cat['articles'] as List).isNotEmpty) ...[
              Padding(padding: const EdgeInsets.only(top: 10, bottom: 4), child: Text('${cat['name']}'.toUpperCase(), style: const TextStyle(color: C.subtle, fontSize: 11, letterSpacing: 1))),
              for (final a in (cat['articles'] as List))
                InkWell(
                  borderRadius: BorderRadius.circular(8), onTap: () => context.go('/documentation/${a['slug']}'),
                  child: Container(width: double.infinity, padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(color: current == a['slug'] ? C.primary.withValues(alpha: 0.2) : null, borderRadius: BorderRadius.circular(8)),
                      child: Text('${a['title']}', style: TextStyle(fontSize: 14, color: current == a['slug'] ? C.light : C.text))),
                ),
            ],
      ]);
}

class _SearchResults extends StatelessWidget {
  final List results;
  const _SearchResults(this.results);
  @override
  Widget build(BuildContext context) => results.isEmpty
      ? const Padding(padding: EdgeInsets.all(16), child: Text('No articles found.', style: TextStyle(color: C.subtle)))
      : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final r in results)
            ListTile(dense: true, contentPadding: EdgeInsets.zero, title: Text('${r['title']}'), subtitle: Text('${r['summary']}', maxLines: 2, overflow: TextOverflow.ellipsis), onTap: () => context.go('/documentation/${r['slug']}')),
        ]);
}

class _Index extends StatelessWidget {
  final List<Map<String, dynamic>> cats;
  const _Index({required this.cats});
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const PageTitle('Documentation', subtitle: 'Step-by-step guides for installing, using and troubleshooting NeuroDesk Ai.'),
        if (cats.every((c) => (c['articles'] as List).isEmpty)) const EmptyState(icon: Icons.menu_book_outlined, title: 'No articles yet'),
        for (final cat in cats)
          if ((cat['articles'] as List).isNotEmpty)
            Padding(padding: const EdgeInsets.only(bottom: 16), child: DashCard(title: '${cat['name']}', child: Column(children: [
              for (final a in (cat['articles'] as List))
                ListTile(contentPadding: EdgeInsets.zero, title: Text('${a['title']}', style: const TextStyle(fontWeight: FontWeight.w600)), subtitle: Text('${a['summary']}', style: const TextStyle(color: C.subtle)),
                    trailing: const Icon(Icons.chevron_right), onTap: () => context.go('/documentation/${a['slug']}')),
            ]))),
      ]);
}

class _Article extends ConsumerStatefulWidget {
  final String slug;
  final List<Map<String, dynamic>> flat;
  const _Article({required this.slug, required this.flat});
  @override
  ConsumerState<_Article> createState() => _ArticleState();
}

class _ArticleState extends ConsumerState<_Article> {
  bool voted = false;

  @override
  void didUpdateWidget(covariant _Article old) {
    super.didUpdateWidget(old);
    if (old.slug != widget.slug) voted = false;
  }

  Future<void> _vote(bool yes) async {
    try {
      await ref.read(apiProvider).form('/portal/docs/${widget.slug}/feedback', {'helpful': yes});
      if (mounted) setState(() => voted = true);
    } catch (e) {
      if (mounted) toast(context, '$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i = widget.flat.indexWhere((a) => a['slug'] == widget.slug);
    final prev = i > 0 ? widget.flat[i - 1] : null;
    final next = i >= 0 && i < widget.flat.length - 1 ? widget.flat[i + 1] : null;
    final related = i < 0 ? [] : widget.flat.where((a) => a['category_id'] == widget.flat[i]['category_id'] && a['slug'] != widget.slug).take(3).toList();
    return AsyncView<Map<String, dynamic>>(
      key: ValueKey(widget.slug),
      load: () async => Map<String, dynamic>.from(await ref.read(apiProvider).get('/portal/docs/${widget.slug}')),
      builder: (c, a, _) {
        final headings = RegExp(r'^##\s+(.+)$', multiLine: true).allMatches('${a['body_md']}').map((m) => m.group(1)!).toList();
        final article = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Breadcrumbs([('Documentation', () => context.go('/documentation')), if (i >= 0) ('${widget.flat[i]['category']}', null), ('${a['title']}', null)]),
          Text('${a['title']}', style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text('Updated ${fmtDate(a['updated_at'])}', style: const TextStyle(color: C.subtle, fontSize: 12)),
          const SizedBox(height: 20),
          MarkdownView('${a['body_md']}'),
          const SizedBox(height: 28),
          DashCard(child: Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(voted ? 'Thanks for your feedback!' : 'Was this article helpful?'),
            if (!voted) ...[OutlinedButton.icon(onPressed: () => _vote(true), icon: const Icon(Icons.thumb_up_outlined, size: 18), label: const Text('Yes')), OutlinedButton.icon(onPressed: () => _vote(false), icon: const Icon(Icons.thumb_down_outlined, size: 18), label: const Text('No'))],
          ])),
          const SizedBox(height: 16),
          Row(children: [
            if (prev != null) Expanded(child: OutlinedButton(onPressed: () => context.go('/documentation/${prev['slug']}'), child: Text('← ${prev['title']}', overflow: TextOverflow.ellipsis))) else const Spacer(),
            const SizedBox(width: 12),
            if (next != null) Expanded(child: OutlinedButton(onPressed: () => context.go('/documentation/${next['slug']}'), child: Text('${next['title']} →', overflow: TextOverflow.ellipsis))) else const Spacer(),
          ]),
          if (related.isNotEmpty) ...[
            const SizedBox(height: 24),
            const Text('Related articles', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            for (final r in related) ListTile(contentPadding: EdgeInsets.zero, title: Text('${r['title']}'), onTap: () => context.go('/documentation/${r['slug']}')),
          ],
        ]);
        if (isNarrow(context) || headings.length < 2) return article;
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: article),
          const SizedBox(width: 24),
          SizedBox(width: 200, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('ON THIS PAGE', style: TextStyle(color: C.subtle, fontSize: 11, letterSpacing: 1)),
            const SizedBox(height: 8),
            for (final h in headings) Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text(h, style: const TextStyle(color: C.subtle, fontSize: 13))),
          ])),
        ]);
      },
    );
  }
}
