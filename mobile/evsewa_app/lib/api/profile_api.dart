import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';
import '../models/profile.dart';
import '../models/reservation.dart';

Future<UserProfile?> fetchProfile(String token) async {
  try {
    final response = await http.get(
      Uri.parse('$apiBaseUrl/profile/'),
      headers: {'Authorization': 'Bearer $token'},
    );
    if (response.statusCode != 200) return null;
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return UserProfile.fromJson(data);
  } catch (_) {
    return null;
  }
}

Future<List<Reservation>> fetchReservations(String token) async {
  try {
    final response = await http.get(
      Uri.parse('$apiBaseUrl/profile/reservations'),
      headers: {'Authorization': 'Bearer $token'},
    );
    if (response.statusCode != 200) return [];
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final upcoming = (data['upcoming'] as List? ?? [])
        .map((e) => Reservation.fromJson(e as Map<String, dynamic>))
        .toList();
    final past = (data['past'] as List? ?? [])
        .map((e) => Reservation.fromJson(e as Map<String, dynamic>))
        .toList();
    return [...upcoming, ...past];
  } catch (_) {
    return [];
  }
}

Future<List<Reservation>> fetchChargingHistory(String token) async {
  try {
    final response = await http.get(
      Uri.parse('$apiBaseUrl/profile/charging-history'),
      headers: {'Authorization': 'Bearer $token'},
    );
    if (response.statusCode != 200) return [];
    final data = jsonDecode(response.body) as List<dynamic>;
    return data
        .map((e) => Reservation.fromJson(e as Map<String, dynamic>))
        .toList();
  } catch (_) {
    return [];
  }
}

Future<UserProfile?> updatePhone(String token, String phone) async {
  try {
    final response = await http.patch(
      Uri.parse('$apiBaseUrl/profile/phone'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'phone': phone}),
    );
    if (response.statusCode != 200) return null;
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return UserProfile.fromJson(data);
  } catch (_) {
    return null;
  }
}

Future<UserProfile?> updateName(String token, String fullName) async {
  try {
    final response = await http.patch(
      Uri.parse('$apiBaseUrl/profile/name'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'full_name': fullName}),
    );
    if (response.statusCode != 200) return null;
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return UserProfile.fromJson(data);
  } catch (_) {
    return null;
  }
}

Future<bool> changePassword({
  required String token,
  required String oldPassword,
  required String newPassword,
}) async {
  try {
    final response = await http.patch(
      Uri.parse('$apiBaseUrl/profile/password'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'old_password': oldPassword,
        'new_password': newPassword,
      }),
    );
    return response.statusCode == 200;
  } catch (_) {
    return false;
  }
}
Future<bool> uploadProfilePhoto(String token, String filePath) async {
  try {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$apiBaseUrl/profile/upload-picture'),
    );
    request.headers['Authorization'] = 'Bearer $token';
    request.files.add(await http.MultipartFile.fromPath('file', filePath));
    final response = await request.send();
    return response.statusCode == 200;
  } catch (_) {
    return false;
  }
}

Future<UserProfile?> clearProfilePhoto(String token) async {
  try {
    final response = await http.delete(
      Uri.parse('$apiBaseUrl/profile/upload-picture'),
      headers: {'Authorization': 'Bearer $token'},
    );
    if (response.statusCode != 200) return null;
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return UserProfile.fromJson(data);
  } catch (_) {
    return null;
  }
}

Future<bool> requestDeleteAccountOtp(String token) async {
  try {
    final response = await http.post(
      Uri.parse('$apiBaseUrl/profile/delete-account/request-otp'),
      headers: {'Authorization': 'Bearer $token'},
    );
    return response.statusCode == 200;
  } catch (_) {
    return false;
  }
}

Future<bool> deleteAccountWithOtp({
  required String token,
  required String otp,
}) async {
  try {
    final request = http.Request(
      'DELETE',
      Uri.parse('$apiBaseUrl/profile/delete-account'),
    );
    request.headers['Authorization'] = 'Bearer $token';
    request.headers['Content-Type'] = 'application/json';
    request.body = jsonEncode({'otp': otp});
    final streamed = await request.send();
    return streamed.statusCode == 200;
  } catch (_) {
    return false;
  }
}

Future<Map<int, String>> fetchStationNames() async {
  try {
    final response = await http.get(Uri.parse('$apiBaseUrl/stations'));
    if (response.statusCode != 200) return {};
    final data = jsonDecode(response.body) as List<dynamic>;
    final map = <int, String>{};
    for (final item in data) {
      final station = item as Map<String, dynamic>;
      final id = station['id'] as int?;
      final name = station['name']?.toString();
      if (id != null && name != null && name.isNotEmpty) {
        map[id] = name;
      }
    }
    return map;
  } catch (_) {
    return {};
  }
}
