import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'network/api_client.dart';
import 'config/app_config.dart';

/// The signed-in user (name, email, picture), from GET /auth/profile.
class Profile {
  final int id;
  final String name;
  final String email;
  final String? avatarUrl;
  final DateTime? createdAt;
  const Profile({required this.id, required this.name, required this.email, this.avatarUrl, this.createdAt});

  String get initials {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return email.isNotEmpty ? email[0].toUpperCase() : '?';
    return (parts.first[0] + (parts.length > 1 ? parts.last[0] : '')).toUpperCase();
  }

  /// The picture's full address (the server stores a path relative to itself).
  String? get avatar => avatarUrl == null || avatarUrl!.isEmpty
      ? null
      : (avatarUrl!.startsWith('http') ? avatarUrl : '${AppConfig.backendUrl}$avatarUrl');
}

final profileProvider = FutureProvider<Profile?>((ref) async {
  final res = await apiClient.get('/auth/profile');
  if (res.statusCode != 200) return null;
  final d = jsonDecode(res.body) as Map<String, dynamic>;
  return Profile(
    id: d['id'] as int,
    name: (d['name'] as String?) ?? '',
    email: (d['email'] as String?) ?? '',
    avatarUrl: d['avatar_url'] as String?,
    createdAt: DateTime.tryParse((d['created_at'] as String?) ?? ''),
  );
});
