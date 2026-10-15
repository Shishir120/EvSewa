import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';

class ReservationResult {
  ReservationResult({required this.ok, this.message, this.data});

  final bool ok;
  final String? message;
  final Map<String, dynamic>? data;
}

Future<ReservationResult> createQuickReservation({
  required String token,
  required int stationId,
  required String startTimeAmPm,
  required int currentPercent,
  required int targetPercent,
  required double batteryCapacityKwh,
  int? portNumber,
}) async {
  try {
    final response = await http
        .post(
          Uri.parse('$apiBaseUrl/profile/reservations/quick'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode({
            'station_id': stationId,
            'port_number': portNumber,
            'start_time_ampm': startTimeAmPm,
            'current_percent': currentPercent,
            'target_percent': targetPercent,
            'battery_capacity_kwh': batteryCapacityKwh,
          }),
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      return ReservationResult(
        ok: false,
        message: _friendlyReservationError(response.statusCode, response.body),
      );
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return ReservationResult(ok: true, data: data);
  } catch (_) {
    return ReservationResult(ok: false, message: 'Reservation failed');
  }
}

Future<ReservationResult> joinQueueReservation({
  required String token,
  required int stationId,
  required int currentPercent,
  required int targetPercent,
  required double batteryCapacityKwh,
  int? portNumber,
}) async {
  try {
    final response = await http
        .post(
          Uri.parse('$apiBaseUrl/profile/reservations/queue'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode({
            'station_id': stationId,
            'port_number': portNumber,
            'current_percent': currentPercent,
            'target_percent': targetPercent,
            'battery_capacity_kwh': batteryCapacityKwh,
          }),
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      return ReservationResult(
        ok: false,
        message: _friendlyReservationError(response.statusCode, response.body),
      );
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return ReservationResult(ok: true, data: data);
  } catch (_) {
    return ReservationResult(ok: false, message: 'Queue failed');
  }
}

Future<ReservationResult> completeReservation({
  required String token,
  required int reservationId,
}) async {
  try {
    final response = await http
        .patch(
          Uri.parse('$apiBaseUrl/profile/reservations/$reservationId/complete'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      return ReservationResult(
        ok: false,
        message: _friendlyReservationError(response.statusCode, response.body),
      );
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return ReservationResult(ok: true, data: data);
  } catch (_) {
    return ReservationResult(ok: false, message: 'Complete failed');
  }
}

Future<ReservationResult> cancelReservation({
  required String token,
  required int reservationId,
}) async {
  try {
    final response = await http
        .delete(
          Uri.parse('$apiBaseUrl/profile/reservations/$reservationId'),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      return ReservationResult(
        ok: false,
        message: _friendlyReservationError(response.statusCode, response.body),
      );
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return ReservationResult(ok: true, data: data);
  } catch (_) {
    return ReservationResult(ok: false, message: 'Cancel failed');
  }
}

String _extractError(String body) {
  try {
    final json = jsonDecode(body) as Map<String, dynamic>;
    return json['detail']?.toString() ?? 'Request failed';
  } catch (_) {
    return 'Request failed';
  }
}

String _friendlyReservationError(int statusCode, String body) {
  if (statusCode == 400) {
    final detail = _extractError(body);
    return detail.isNotEmpty
        ? detail
        : 'Invalid request. Please check your input.';
  }
  if (statusCode == 401) return 'Please login again.';
  if (statusCode == 403) return 'Not allowed.';
  if (statusCode == 404) return 'Station not found.';
  if (statusCode == 409) {
    final detail = _extractError(body);
    if (detail.toLowerCase().contains('active booking')) {
      return 'You already have an active booking.';
    }
    return detail;
  }
  return _extractError(body);
}
