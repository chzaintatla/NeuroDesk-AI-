import 'package:flutter/material.dart';
import 'package:neurodesk_mobile/core/network/api_client.dart';
import 'package:neurodesk_mobile/core/network/network_config.dart';
import 'package:neurodesk_mobile/core/theme.dart';
import 'package:neurodesk_mobile/features/auth/views/login_screen.dart';

class ServerConfigScreen extends StatefulWidget {
  /// When true, saving navigates to LoginScreen (used during onboarding).
  /// When false, saving just pops back (used from profile settings).
  final bool navigateToLogin;

  const ServerConfigScreen({super.key, this.navigateToLogin = true});

  @override
  State<ServerConfigScreen> createState() => _ServerConfigScreenState();
}

class _ServerConfigScreenState extends State<ServerConfigScreen> {
  final _formKey = GlobalKey<FormState>();
  final _urlController = TextEditingController();
  bool _isTesting = false;
  String? _testResult;
  bool _testSuccess = false;

  @override
  void initState() {
    super.initState();
    _loadSaved();
  }

  Future<void> _loadSaved() async {
    final saved = await getServerUrl();
    if (saved.isNotEmpty) {
      _urlController.text = saved;
    } else {
      _urlController.text = 'http://';
    }
  }

  Future<void> _testConnection() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _isTesting = true;
      _testResult = null;
    });

    final url = _urlController.text.trim().replaceAll(RegExp(r'/+$'), '');
    try {
      await setServerUrl(url);
      apiClient.refreshBaseUrl();

      final response = await apiClient.get('/health');
      if (response.statusCode == 200) {
        setState(() {
          _testSuccess = true;
          _testResult = 'Connected! Server is online.';
        });
      } else {
        setState(() {
          _testSuccess = false;
          _testResult = 'Server responded with status ${response.statusCode}.';
        });
      }
    } catch (e) {
      setState(() {
        _testSuccess = false;
        _testResult = 'Cannot reach server: $e';
      });
    } finally {
      setState(() => _isTesting = false);
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final url = _urlController.text.trim().replaceAll(RegExp(r'/+$'), '');
    await setServerUrl(url);
    apiClient.refreshBaseUrl();
    if (!mounted) return;
    if (widget.navigateToLogin) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
      );
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.cardDark,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 40),
                Row(
                  children: [
                    Text(
                      'NeuroDesk ',
                      style: Theme.of(context).textTheme.displayLarge?.copyWith(
                            color: Colors.white,
                            fontSize: 32,
                          ),
                    ),
                    Text(
                      'AI',
                      style: Theme.of(context).textTheme.displayLarge?.copyWith(
                            color: AppTheme.primaryBlue,
                            fontSize: 32,
                          ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Server Setup',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: Colors.white70,
                        fontSize: 20,
                      ),
                ),
                const SizedBox(height: 40),
                Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Backend Server URL',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          color: AppTheme.textDark,
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Enter your PC\'s IP address or public URL where the NeuroDesk backend is running.',
                        style: TextStyle(fontSize: 13, color: Colors.grey),
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _urlController,
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        decoration: const InputDecoration(
                          hintText: 'e.g. http://192.168.1.5:8001',
                          prefixIcon: Icon(Icons.link),
                          border: OutlineInputBorder(),
                        ),
                        validator: (v) {
                          if (v == null || v.trim().isEmpty) return 'URL is required';
                          final uri = Uri.tryParse(v.trim());
                          if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
                            return 'Must start with http:// or https://';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 16),
                      if (_testResult != null)
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: _testSuccess
                                ? AppTheme.successGreen.withOpacity(0.1)
                                : Colors.red.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                _testSuccess ? Icons.check_circle : Icons.error,
                                color: _testSuccess ? AppTheme.successGreen : Colors.red,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _testResult!,
                                  style: TextStyle(
                                    color: _testSuccess ? AppTheme.successGreen : Colors.red,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (_testResult != null) const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: _isTesting ? null : _testConnection,
                              child: _isTesting
                                  ? const SizedBox(
                                      height: 16,
                                      width: 16,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Text('Test Connection'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: ElevatedButton(
                              onPressed: _isTesting ? null : _save,
                              child: const Text('Save & Continue'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 32),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white10,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: const [
                      Text(
                        'How to find your server URL',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      SizedBox(height: 12),
                      _HintRow(
                        icon: Icons.wifi,
                        text: 'Same WiFi: use your PC\'s local IP\n(e.g. http://192.168.1.X:8001)',
                      ),
                      SizedBox(height: 8),
                      _HintRow(
                        icon: Icons.public,
                        text: 'From internet: use ngrok or your router\'s public IP with port 8001 forwarded',
                      ),
                      SizedBox(height: 8),
                      _HintRow(
                        icon: Icons.info_outline,
                        text: 'On Windows: run "ipconfig" in Command Prompt to find your IPv4 address',
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }
}

class _HintRow extends StatelessWidget {
  final IconData icon;
  final String text;

  const _HintRow({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: AppTheme.primaryBlue, size: 18),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
        ),
      ],
    );
  }
}
