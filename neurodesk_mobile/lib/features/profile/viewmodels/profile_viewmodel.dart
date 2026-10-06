import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/network/api_client.dart';

class UserProfile {
  final int id;
  final String name;
  final String email;
  final DateTime? createdAt; // null for accounts made before the server recorded it

  UserProfile({required this.id, required this.name, required this.email, this.createdAt});

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      id: json['id'],
      name: json['name'],
      email: json['email'],
      createdAt: DateTime.tryParse('${json['created_at'] ?? ''}')?.toLocal(),
    );
  }
}

class ProfileViewModel extends Notifier<AsyncValue<UserProfile?>> {
  @override
  AsyncValue<UserProfile?> build() {
    _fetchProfile();
    return const AsyncValue.loading();
  }

  Future<void> _fetchProfile() async {
    try {
      final response = await apiClient.get('/auth/profile');
      if (response.statusCode == 200) {
        state = AsyncValue.data(UserProfile.fromJson(response.data));
      } else {
        state = AsyncValue.error('Failed to load profile', StackTrace.current);
      }
    } catch (e, stack) {
      state = AsyncValue.error(e.toString(), stack);
    }
  }

  Future<void> refresh() => _fetchProfile();

  Future<bool> updateProfile(String newName) async {
    try {
      final response = await apiClient.put('/auth/update-profile?name=${Uri.encodeQueryComponent(newName)}');
      if (response.statusCode == 200) {
        _fetchProfile(); // refresh data
        return true;
      }
    } catch (e) {
      // Handle error
    }
    return false;
  }
}

final profileViewModelProvider = NotifierProvider<ProfileViewModel, AsyncValue<UserProfile?>>(() {
  return ProfileViewModel();
});
