import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme.dart';
import '../../../core/responsive_layout.dart';

class SchedulesScreen extends ConsumerWidget {
  const SchedulesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SingleChildScrollView(
        padding: EdgeInsets.all(responsive.paddingMargin30),
        child: Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: AppTheme.backgroundWhite,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.borderGrey),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text('Upcoming', style: TextStyle(fontWeight: FontWeight.bold, color: AppTheme.primaryBlue, decoration: TextDecoration.underline, decorationThickness: 2)),
                  const SizedBox(width: 24),
                  const Text('All Schedules', style: TextStyle(color: AppTheme.textLight)),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () {},
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('Add Schedule'),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              
              _scheduleRow('Read Emails', 'Every day', '08:00 AM', Icons.email, AppTheme.primaryBlue, true),
              const SizedBox(height: 12),
              _scheduleRow('Backup Files', 'Every day', '09:00 PM', Icons.cloud_upload, AppTheme.primaryBlue, true),
              const SizedBox(height: 12),
              _scheduleRow('Shutdown PC', 'Every day', '11:00 PM', Icons.power_settings_new, AppTheme.errorRed, true),
              const SizedBox(height: 12),
              _scheduleRow('System Cleanup', 'Every Sunday', '10:00 AM', Icons.cleaning_services, AppTheme.successGreen, false),
              const SizedBox(height: 12),
              _scheduleRow('Weekly Report', 'Every Friday', '06:00 PM', Icons.description, AppTheme.primaryBlue, true),
            ],
          ),
        ),
      ),
    );
  }

  Widget _scheduleRow(String title, String subtitle, String time, IconData icon, Color iconBgColor, bool isOn) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.backgroundWhite,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.borderGrey),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: iconBgColor.withOpacity(0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: iconBgColor, size: 20),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                Text(subtitle, style: const TextStyle(color: AppTheme.textLight, fontSize: 12)),
              ],
            ),
          ),
          Text(time, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
          const SizedBox(width: 24),
          Switch(
            value: isOn,
            onChanged: (val) {},
            activeColor: AppTheme.primaryBlue,
          ),
        ],
      ),
    );
  }
}
