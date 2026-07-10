import 'package:flutter/material.dart';
import 'package:neurodesk_mobile/core/theme.dart';

import 'package:neurodesk_mobile/features/history/viewmodels/history_viewmodel.dart';

class TaskDetailScreen extends StatelessWidget {
  final CommandModel? command;
  const TaskDetailScreen({super.key, this.command});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text('Task #${command?.id.toString().padLeft(3, '0') ?? '123'}'),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.share_outlined),
            onPressed: () {},
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          children: [
            _buildHeaderCard(),
            const SizedBox(height: 24),
            _buildDetailsCard(),
            const SizedBox(height: 24),
            _buildLogsCard(context),
            const SizedBox(height: 24),
            _buildResultCard(context),
          ],
        ),
      ),
    );
  }

  Widget _buildHeaderCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: const Icon(Icons.web, color: Colors.blue, size: 40),
          ),
          const SizedBox(width: 16),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(command?.command ?? 'Open Chrome', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: AppTheme.textDark)),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: AppTheme.successGreen.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(command?.status == 'completed' ? Icons.check_circle : Icons.access_time, 
                         color: command?.status == 'completed' ? AppTheme.successGreen : Colors.orange, size: 16),
                    const SizedBox(width: 4),
                    Text(command?.status == 'completed' ? 'Completed' : 'Pending', 
                         style: TextStyle(color: command?.status == 'completed' ? AppTheme.successGreen : Colors.orange, fontSize: 12, fontWeight: FontWeight.bold)),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDetailsCard() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          _buildDetailRow('Started At', '${command?.formattedTime ?? "10:15 AM"} | ${command?.relativeDay ?? "Today"}'),
          const Divider(height: 1, color: Color(0xFFE2E8F0)),
          _buildDetailRow('Completed At', '${command?.formattedTime ?? "10:15 AM"} | ${command?.relativeDay ?? "Today"}'),
          const Divider(height: 1, color: Color(0xFFE2E8F0)),
          _buildDetailRow('Duration', '00:05 sec'),
        ],
      ),
    );
  }

  Widget _buildDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 16, color: AppTheme.textDark, fontWeight: FontWeight.w500)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 16, color: AppTheme.textLight),
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLogsCard(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Logs', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 18)),
          const SizedBox(height: 16),
          _buildLogItem('Initializing...'),
          const Divider(height: 24, color: Color(0xFFE2E8F0)),
          _buildLogItem('Command executed'),
          const Divider(height: 24, color: Color(0xFFE2E8F0)),
          _buildLogItem('Waiting for result'),
        ],
      ),
    );
  }

  Widget _buildLogItem(String text) {
    return Row(
      children: [
        const Icon(Icons.check_circle, color: AppTheme.successGreen, size: 20),
        const SizedBox(width: 16),
        Expanded(child: Text(text, style: const TextStyle(fontSize: 16, color: AppTheme.textDark))),
        const Icon(Icons.check_circle, color: AppTheme.successGreen, size: 20),
      ],
    );
  }

  Widget _buildResultCard(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Result', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 18)),
                const SizedBox(height: 16),
                Text(command?.status == 'completed' ? 'Success' : 'Pending', 
                     style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: command?.status == 'completed' ? AppTheme.successGreen : Colors.orange)),
                const SizedBox(height: 8),
                Text(command?.result ?? 'Task executed successfully.', style: const TextStyle(fontSize: 16, color: AppTheme.textDark, height: 1.5)),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: const BoxDecoration(
              color: AppTheme.successGreen,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.check, color: Colors.white, size: 40),
          ),
        ],
      ),
    );
  }
}
