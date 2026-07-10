import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import '../../../core/theme.dart';
import '../../../core/responsive_layout.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Settings Sidebar
          if (responsive.screenWidth > 600)
            Container(
              width: 250,
              decoration: const BoxDecoration(
                border: Border(right: BorderSide(color: AppTheme.borderGrey)),
              ),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _settingsMenu('assets/images/settings.svg', 'General', true),
                  _settingsMenu('assets/images/agent.svg', 'Agent', false),
                  _settingsMenu('assets/images/connection.svg', 'Connection', false),
                  _settingsMenu('assets/images/notifications.svg', 'Notifications', false),
                  _settingsMenu('assets/images/security.svg', 'Security', false),
                  _settingsMenu('assets/images/automation.svg', 'Automation', false),
                  _settingsMenu('assets/images/advanced.svg', 'Advanced', false),
                ],
              ),
            ),
          
          // Settings Content
          Expanded(
            child: SingleChildScrollView(
              padding: EdgeInsets.all(responsive.paddingMargin40),
              child: Container(
                padding: const EdgeInsets.all(30),
                decoration: BoxDecoration(
                  color: AppTheme.backgroundWhite,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.borderGrey),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('General Settings', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 24),
                    
                    _switchSetting('Start application on system startup', true),
                    const SizedBox(height: 16),
                    _switchSetting('Minimize to tray', true),
                    const SizedBox(height: 24),
                    
                    _dropdownSetting('Theme', 'Light'),
                    const SizedBox(height: 20),
                    _dropdownSetting('Language', 'English'),
                    const SizedBox(height: 20),
                    _dropdownSetting('Time Zone', '(UTC+05:00) Islamabad, Karachi'),
                    
                    const SizedBox(height: 40),
                    const Text('Data & Storage', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 24),
                    
                    _buttonSetting('Clear Cache', 'Open Folder'),
                    const SizedBox(height: 16),
                    _buttonSetting('Logs', 'Open Folder'),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _settingsMenu(String iconPath, String title, bool isSelected) {
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
        color: isSelected ? AppTheme.secondaryBlue : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
      ),
      child: ListTile(
        leading: SvgPicture.asset(
          iconPath,
          colorFilter: ColorFilter.mode(
            isSelected ? AppTheme.primaryBlue : AppTheme.textLight,
            BlendMode.srcIn,
          ),
          width: 20,
          height: 20,
        ),
        title: Text(
          title,
          style: TextStyle(
            color: isSelected ? AppTheme.primaryBlue : AppTheme.textDark,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            fontSize: 14,
          ),
        ),
        onTap: () {},
      ),
    );
  }

  Widget _switchSetting(String label, bool value) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontSize: 14)),
        Switch(
          value: value,
          onChanged: (val) {},
          activeColor: AppTheme.primaryBlue,
        ),
      ],
    );
  }

  Widget _dropdownSetting(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 12, color: AppTheme.textLight, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            border: Border.all(color: AppTheme.borderGrey),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(value, style: const TextStyle(fontSize: 14)),
              const Icon(Icons.keyboard_arrow_down, color: AppTheme.textLight, size: 20),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buttonSetting(String label, String buttonText) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontSize: 14)),
        OutlinedButton(
          onPressed: () {},
          style: OutlinedButton.styleFrom(
            side: const BorderSide(color: AppTheme.borderGrey),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            backgroundColor: AppTheme.secondaryBlue.withOpacity(0.5),
          ),
          child: Text(buttonText, style: const TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.bold)),
        ),
      ],
    );
  }
}
