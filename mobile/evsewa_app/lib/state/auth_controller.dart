import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import 'notifications.dart';

class AuthController extends ChangeNotifier {
  static const Duration _timeout = Duration(seconds: 10);
  String? _token;
  bool _loading = false;
  String? _error;
  bool _initialized = false;

  String? get token => _token;
  bool get isAuthenticated => _token != null;
  bool get loading => _loading;
  String? get error => _error;
  bool get initialized => _initialized;

  Future<void> load() async {
    // Security rule: require login every app launch (no persisted token).
    _token = null;
    _initialized = true;
    notifyListeners();
  }

  Future<bool> login({required String email, required String password}) async {
    if (email.trim().isEmpty || password.trim().isEmpty) {
      _error = 'Email and password are required.';
      notifyListeners();
      return false;
    }
    _setLoading(true);
    _error = null;

    try {
      final response = await http
          .post(
            Uri.parse('$apiBaseUrl/auth/login'),
            headers: {'Content-Type': 'application/x-www-form-urlencoded'},
            body: {'username': email, 'password': password},
          )
          .timeout(_timeout);

      if (response.statusCode != 200) {
        _error = _friendlyError(response.statusCode, response.body);
        _setLoading(false);
        return false;
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      _token = data['access_token']?.toString();
      _setLoading(false);
      return true;
    } catch (e) {
      _error = 'Login failed. Check server connection and try again.';
      _setLoading(false);
      return false;
    }
  }

  Future<bool> register({
    required String fullName,
    required String email,
    required String password,
    String? phone,
  }) async {
    if (fullName.trim().isEmpty ||
        email.trim().isEmpty ||
        password.trim().isEmpty) {
      _error = 'All required fields must be filled.';
      notifyListeners();
      return false;
    }
    _setLoading(true);
    _error = null;
    try {
      final response = await http
          .post(
            Uri.parse('$apiBaseUrl/auth/register'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'full_name': fullName,
              'email': email,
              'phone': phone,
              'password': password,
            }),
          )
          .timeout(_timeout);
      if (response.statusCode != 200) {
        _error = _friendlyError(response.statusCode, response.body);
        _setLoading(false);
        return false;
      }
      _setLoading(false);
      return true;
    } catch (e) {
      _error = 'Registration failed.';
      _setLoading(false);
      return false;
    }
  }

  Future<bool> verifyOtp({required String email, required String otp}) async {
    if (email.trim().isEmpty || otp.trim().isEmpty) {
      _error = 'Email and OTP are required.';
      notifyListeners();
      return false;
    }
    _setLoading(true);
    _error = null;
    try {
      final response = await http
          .post(
            Uri.parse('$apiBaseUrl/auth/verify-otp'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'email': email, 'otp': otp}),
          )
          .timeout(_timeout);
      if (response.statusCode != 200) {
        _error = _friendlyError(response.statusCode, response.body);
        _setLoading(false);
        return false;
      }
      _setLoading(false);
      return true;
    } catch (e) {
      _error = 'OTP verification failed.';
      _setLoading(false);
      return false;
    }
  }

  Future<void> logout() async {
    await NotificationService.dismissActiveUserNotifications();
    _token = null;
    notifyListeners();
  }

  void onAppPaused() {}

  Future<void> onAppResumed() async {}

  Future<bool> requestPasswordReset({required String email}) async {
    if (email.trim().isEmpty) {
      _error = 'Email is required.';
      notifyListeners();
      return false;
    }
    _setLoading(true);
    _error = null;
    try {
      final response = await http
          .post(
            Uri.parse('$apiBaseUrl/auth/forgot-password'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'email': email}),
          )
          .timeout(_timeout);
      if (response.statusCode != 200) {
        _error = _friendlyError(response.statusCode, response.body);
        _setLoading(false);
        return false;
      }
      _setLoading(false);
      return true;
    } catch (_) {
      _error = 'Reset request failed.';
      _setLoading(false);
      return false;
    }
  }

  Future<bool> resetPassword({
    required String email,
    required String code,
    required String newPassword,
  }) async {
    if (email.trim().isEmpty ||
        code.trim().isEmpty ||
        newPassword.trim().isEmpty) {
      _error = 'All fields are required.';
      notifyListeners();
      return false;
    }
    _setLoading(true);
    _error = null;
    try {
      final response = await http
          .post(
            Uri.parse('$apiBaseUrl/auth/reset-password'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'email': email,
              'code': code,
              'new_password': newPassword,
            }),
          )
          .timeout(_timeout);
      if (response.statusCode != 200) {
        _error = _friendlyError(response.statusCode, response.body);
        _setLoading(false);
        return false;
      }
      _setLoading(false);
      return true;
    } catch (_) {
      _error = 'Reset failed.';
      _setLoading(false);
      return false;
    }
  }

  void _setLoading(bool value) {
    _loading = value;
    notifyListeners();
  }

  String _extractError(String body) {
    try {
      final json = jsonDecode(body) as Map<String, dynamic>;
      return json['detail']?.toString() ?? 'Request failed';
    } catch (_) {
      return 'Request failed';
    }
  }

  String _friendlyError(int statusCode, String body) {
    if (statusCode == 400) return 'Invalid request. Please check your input.';
    if (statusCode == 401) return 'Invalid email or password.';
    if (statusCode == 403) return 'Please verify your account first.';
    if (statusCode == 404) {
      final detail = _extractError(body);
      if (detail.toLowerCase() == 'not registered') return 'not registered';
      return 'Account not found.';
    }
    if (statusCode == 409) return 'This account already exists.';
    return _extractError(body);
  }
}
