import 'package:flutter/material.dart';
import 'package:neurodesk/core/theme.dart';

class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      body: SingleChildScrollView(
        child: Column(
          children: [
            Stack(
              children: [
                Container(
                  height: 350,
                  color: AppTheme.primaryBlue,
                ),
                SafeArea(
                  child: Column(
                    children: [
                      Align(
                        alignment: Alignment.topLeft,
                        child: IconButton(
                          icon: const Icon(Icons.arrow_back, color: Colors.white),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Center(
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Image.asset(
                              'assets/images/app_logo.png',
                              height: 60,
                            ),
                            const SizedBox(width: 16),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const Text(
                                      'NeuroDesk ',
                                      style: TextStyle(color: Colors.white, fontSize: 32, fontWeight: FontWeight.bold),
                                    ),
                                    Text(
                                      'AI',
                                      style: TextStyle(color: Colors.blue[200], fontSize: 32, fontWeight: FontWeight.bold),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                const Text(
                                  'Think. Command. Done.',
                                  style: TextStyle(color: Colors.white, fontSize: 16),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 48),
                      Container(
                        margin: const EdgeInsets.symmetric(horizontal: 24.0),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.all(24.0),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: const [
                                  Text('Version', style: TextStyle(fontSize: 18, color: AppTheme.textDark, fontWeight: FontWeight.w500)),
                                  Text('1.0.0', style: TextStyle(fontSize: 16, color: AppTheme.textLight)),
                                ],
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 24.0).copyWith(bottom: 24.0),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: const [
                                  Text('Build', style: TextStyle(fontSize: 18, color: AppTheme.textDark, fontWeight: FontWeight.w500)),
                                  Text('100', style: TextStyle(fontSize: 16, color: AppTheme.textLight)),
                                ],
                              ),
                            ),
                            const Divider(height: 1, color: Color(0xFFE2E8F0)),
                            _buildInfoTile(Icons.article_outlined, 'What\'s New'),
                            const Divider(height: 1, color: Color(0xFFE2E8F0)),
                            _buildInfoTile(Icons.description_outlined, 'Terms of Service'),
                            const Divider(height: 1, color: Color(0xFFE2E8F0)),
                            _buildInfoTile(Icons.privacy_tip_outlined, 'Privacy Policy'),
                            const Divider(height: 1, color: Color(0xFFE2E8F0)),
                            _buildInfoTile(Icons.code, 'Open Source Licenses'),
                          ],
                        ),
                      ),
                      const SizedBox(height: 48),
                      const Text(
                        '© 2024 NeuroDesk AI. All rights reserved.',
                        style: TextStyle(color: AppTheme.textLight, fontSize: 14),
                      ),
                      const SizedBox(height: 32),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInfoTile(IconData icon, String title) {
    return Material(type: MaterialType.transparency, child: ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 8.0),
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppTheme.primaryBlue, width: 1.5),
        ),
        child: Icon(icon, color: AppTheme.primaryBlue, size: 24),
      ),
      title: Text(title, style: const TextStyle(fontSize: 18, color: AppTheme.textDark, fontWeight: FontWeight.w500)),
      trailing: const Icon(Icons.chevron_right, color: AppTheme.textDark),
      onTap: () {},
    ));
  }
}
