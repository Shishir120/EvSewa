import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';
import '../models/vehicle.dart';

Future<List<Vehicle>> fetchVehicles(String token) async {
  try {
    final response = await http.get(
      Uri.parse('$apiBaseUrl/profile/vehicles'),
      headers: {'Authorization': 'Bearer $token'},
    );
    if (response.statusCode != 200) return [];
    final data = jsonDecode(response.body) as List<dynamic>;
    return data.map((e) => Vehicle.fromJson(e as Map<String, dynamic>)).toList();
  } catch (_) {
    return [];
  }
}

Future<Vehicle?> addVehicle({
  required String token,
  required String type,
  required String model,
  String? connectorTypes,
}) async {
  try {
    final response = await http.post(
      Uri.parse('$apiBaseUrl/profile/vehicles'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'type': type,
        'model': model,
        'connector_types': connectorTypes,
      }),
    );
    if (response.statusCode != 200) return null;
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return Vehicle.fromJson(data);
  } catch (_) {
    return null;
  }
}

Future<Vehicle?> uploadVehiclePhoto({
  required String token,
  required int vehicleId,
  required String filePath,
}) async {
  try {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$apiBaseUrl/profile/vehicles/$vehicleId/upload-photo'),
    );
    request.headers['Authorization'] = 'Bearer $token';
    request.files.add(await http.MultipartFile.fromPath('file', filePath));
    final response = await request.send();
    if (response.statusCode != 200) return null;
    final data = await response.stream.bytesToString();
    return Vehicle.fromJson(jsonDecode(data) as Map<String, dynamic>);
  } catch (_) {
    return null;
  }
}

Future<bool> deleteVehicle({
  required String token,
  required int vehicleId,
}) async {
  try {
    final response = await http.delete(
      Uri.parse('$apiBaseUrl/profile/vehicles/$vehicleId'),
      headers: {'Authorization': 'Bearer $token'},
    );
    return response.statusCode == 200;
  } catch (_) {
    return false;
  }
}

Future<List<String>> fetchVehicleTypeOptions() async {
  try {
    final response = await http.get(Uri.parse('$apiBaseUrl/stations'));
    if (response.statusCode != 200) {
      return const ['car', 'bike'];
    }
    final data = jsonDecode(response.body) as List<dynamic>;
    final values = <String>{};
    for (final item in data) {
      final map = item as Map<String, dynamic>;
      final types = map['types'] as List<dynamic>? ?? [];
      for (final raw in types) {
        final value = raw.toString().trim().toLowerCase();
        if (value.isNotEmpty) {
          values.add(value);
        }
      }
    }
    if (values.contains('car')) {
      return const ['car'];
    }
    return const ['car'];
  } catch (_) {
    return const ['car'];
  }
}

Future<List<String>> fetchConnectorOptions() async {
  try {
    final response = await http.get(Uri.parse('$apiBaseUrl/stations'));
    if (response.statusCode != 200) return const ['type2', 'ccs2', 'gb/t'];
    final data = jsonDecode(response.body) as List<dynamic>;
    final connectors = <String>{};

    String normalizeConnector(String raw) {
      final value = raw.trim().toLowerCase();
      if (value.isEmpty) return value;
      if (value == 'type 2' || value == 'type-2') return 'type2';
      if (value == 'ccs' || value == 'ccs-2' || value == 'ccssae') {
        return 'ccs2';
      }
      if (value == 'gbt' || value == 'gb-t') return 'gb/t';
      return value;
    }

    for (final item in data) {
      final station = item as Map<String, dynamic>;
      final plugs =
          (station['ports'] as List<dynamic>? ?? []) +
          (station['plugs'] as List<dynamic>? ?? []);
      for (final plugRaw in plugs) {
        final plug = plugRaw as Map<String, dynamic>;
        final name = normalizeConnector(plug['plug']?.toString() ?? '');
        if (name.isNotEmpty) connectors.add(name);
      }
    }
    if (connectors.isEmpty) return const ['type2', 'ccs2', 'gb/t'];
    final list = connectors.toList()..sort();
    return list;
  } catch (_) {
    return const ['type2', 'ccs2', 'gb/t'];
  }
}
