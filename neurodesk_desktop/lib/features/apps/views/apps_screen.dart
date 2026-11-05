import 'package:neurodesk_desktop/core/widgets/shimmer_kit.dart';
import 'package:flutter/material.dart';
import '../../../core/widgets/approval_card.dart';
import 'package:neurodesk_desktop/core/network/task_origin.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../viewmodels/apps_viewmodel.dart';
import '../../../core/i18n.dart';

class AppsScreen extends ConsumerStatefulWidget {
  const AppsScreen({super.key});

  @override
  ConsumerState<AppsScreen> createState() => _AppsScreenState();
}

class _AppsScreenState extends ConsumerState<AppsScreen> with SingleTickerProviderStateMixin, TaskOriginScreen<AppsScreen> {
  @override
  String get originSurface => 'applications';
  @override
  String get originRoute => '/apps';

  late final TabController _tabController;
  String _search = '';

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );
    final appsState = ref.watch(appsProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Padding(
        padding: EdgeInsets.all(responsive.paddingMargin30),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const PendingApprovalsBanner(surface: 'applications'),
            // Header
            Row(
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: AppTheme.backgroundWhite,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppTheme.borderGrey),
                    ),
                    child: TextField(
                      decoration: InputDecoration(
                        hintText: tr('Search apps…'),
                        prefixIcon: Icon(Icons.search, color: AppTheme.textLight),
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.symmetric(vertical: 14),
                      ),
                      onChanged: (v) => setState(() => _search = v.toLowerCase()),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                IconButton(
                  icon: const Icon(Icons.refresh, color: AppTheme.primaryBlue),
                  tooltip: tr('Refresh'),
                  onPressed: () => ref.read(appsProvider.notifier).refresh(),
                ),
              ],
            ),
            const SizedBox(height: 20),

            // Tabs
            Container(
              decoration: BoxDecoration(
                color: AppTheme.backgroundWhite,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppTheme.borderGrey),
              ),
              child: TabBar(
                controller: _tabController,
                indicatorColor: AppTheme.primaryBlue,
                labelColor: AppTheme.primaryBlue,
                unselectedLabelColor: AppTheme.textLight,
                tabs: const [
                  Tab(text: 'Installed Apps'),
                  Tab(text: 'Running Processes'),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Tab content
            Expanded(
              child: appsState.when(
                loading: () => const SkeletonList(),
                error: (e, _) => Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.error_outline, color: AppTheme.errorRed, size: 48),
                      const SizedBox(height: 12),
                      Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed)),
                      const SizedBox(height: 16),
                      ElevatedButton(
                        onPressed: () => ref.read(appsProvider.notifier).refresh(),
                        child: Text(tr('Retry')),
                      ),
                    ],
                  ),
                ),
                data: (data) => TabBarView(
                  controller: _tabController,
                  children: [
                    _buildInstalledList(data),
                    _buildRunningList(data),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInstalledList(AppsState data) {
    final filtered = _search.isEmpty
        ? data.installed
        : data.installed.where((a) => a.name.toLowerCase().contains(_search)).toList();

    if (filtered.isEmpty) {
      return Center(
        child: Text(
          _search.isEmpty ? 'No installed apps found.' : 'No apps matching "$_search".',
          style: TextStyle(color: AppTheme.textLight),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: AppTheme.backgroundWhite,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.borderGrey),
      ),
      child: ListView.separated(
        itemCount: filtered.length,
        separatorBuilder: (_, _) => Divider(height: 1, color: AppTheme.borderGrey),
        itemBuilder: (context, i) {
          final app = filtered[i];
          return FadeSlideIn.stagger(index: i, offset: const Offset(20, 0), child: HoverLift(lift: 1, child: ListTile(
            leading: const Icon(Icons.apps, color: AppTheme.primaryBlue),
            title: Text(app.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
            subtitle: Text(
              [if (app.publisher.isNotEmpty) app.publisher, if (app.version.isNotEmpty) 'v${app.version}'].join(' · '),
              style: TextStyle(color: AppTheme.textLight, fontSize: 12),
            ),
            trailing: IconButton(
              icon: const Icon(Icons.play_arrow, color: AppTheme.successGreen),
              tooltip: tr('Open'),
              onPressed: () => ref.read(appsProvider.notifier).openApp(app.name),
            ),
          )));
        },
      ),
    );
  }

  Widget _buildRunningList(AppsState data) {
    final filtered = _search.isEmpty
        ? data.running
        : data.running.where((p) => p.name.toLowerCase().contains(_search) || p.windowTitle.toLowerCase().contains(_search)).toList();

    if (filtered.isEmpty) {
      return Center(
        child: Text(
          _search.isEmpty ? 'No running processes.' : 'No processes matching "$_search".',
          style: TextStyle(color: AppTheme.textLight),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: AppTheme.backgroundWhite,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.borderGrey),
      ),
      child: ListView.separated(
        itemCount: filtered.length,
        separatorBuilder: (_, _) => Divider(height: 1, color: AppTheme.borderGrey),
        itemBuilder: (context, i) {
          final proc = filtered[i];
          return FadeSlideIn.stagger(index: i, offset: const Offset(20, 0), child: HoverLift(lift: 1, child: ListTile(
            leading: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: AppTheme.primaryBlue.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.memory, color: AppTheme.primaryBlue, size: 20),
            ),
            title: Text(proc.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
            subtitle: Text(
              'PID: ${proc.pid}  ·  ${proc.memoryMb}${proc.windowTitle.isNotEmpty ? '  ·  ${proc.windowTitle}' : ''}',
              style: TextStyle(color: AppTheme.textLight, fontSize: 12),
              overflow: TextOverflow.ellipsis,
            ),
            trailing: IconButton(
              icon: const Icon(Icons.close, color: AppTheme.errorRed),
              tooltip: tr('Close / Kill'),
              onPressed: () => _confirmKill(context, proc),
            ),
          )));
        },
      ),
    );
  }

  Future<void> _confirmKill(BuildContext context, RunningProcess proc) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(tr('Close Process')),
        content: Text('Force-close "${proc.name}" (PID ${proc.pid})?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.errorRed),
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Close'), style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(appsProvider.notifier).closeApp(proc.name);
    }
  }
}
