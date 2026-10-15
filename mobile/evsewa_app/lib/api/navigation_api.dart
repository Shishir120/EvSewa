import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

class NavigationRouteResponse {
  NavigationRouteResponse({required this.waypoints, required this.routes});

  final List<NavigationWaypoint> waypoints;
  final List<NavigationRouteOption> routes;

  factory NavigationRouteResponse.fromJson(Map<String, dynamic> json) {
    final waypoints = (json['waypoints'] as List<dynamic>? ?? [])
        .map(
          (item) => NavigationWaypoint.fromJson(item as Map<String, dynamic>),
        )
        .toList();
    final routes = (json['routes'] as List<dynamic>? ?? [])
        .map(
          (item) =>
              NavigationRouteOption.fromJson(item as Map<String, dynamic>),
        )
        .toList();
    return NavigationRouteResponse(waypoints: waypoints, routes: routes);
  }
}

class NavigationWaypoint {
  NavigationWaypoint({required this.name, required this.location});

  final String name;
  final LatLng location;

  factory NavigationWaypoint.fromJson(Map<String, dynamic> json) {
    final rawLocation = json['location'] as List<dynamic>? ?? const [];
    final lon = (rawLocation.elementAtOrNull(0) as num?)?.toDouble() ?? 0;
    final lat = (rawLocation.elementAtOrNull(1) as num?)?.toDouble() ?? 0;
    return NavigationWaypoint(
      name: (json['name'] ?? '').toString(),
      location: LatLng(lat, lon),
    );
  }
}

class NavigationRouteOption {
  NavigationRouteOption({
    required this.distanceMeters,
    required this.durationSeconds,
    required this.path,
    required this.steps,
  });

  final double distanceMeters;
  final double durationSeconds;
  final List<LatLng> path;
  final List<NavigationStep> steps;

  factory NavigationRouteOption.fromJson(Map<String, dynamic> json) {
    final geometry = json['geometry'] as Map<String, dynamic>? ?? const {};
    final coordinates = geometry['coordinates'] as List<dynamic>? ?? const [];
    final path = coordinates.map((coordinate) {
      final point = coordinate as List<dynamic>;
      final lon = (point.elementAtOrNull(0) as num?)?.toDouble() ?? 0;
      final lat = (point.elementAtOrNull(1) as num?)?.toDouble() ?? 0;
      return LatLng(lat, lon);
    }).toList();

    final steps = <NavigationStep>[];
    for (final leg in json['legs'] as List<dynamic>? ?? const []) {
      final legMap = leg as Map<String, dynamic>;
      for (final step in legMap['steps'] as List<dynamic>? ?? const []) {
        steps.add(NavigationStep.fromJson(step as Map<String, dynamic>));
      }
    }

    return NavigationRouteOption(
      distanceMeters: (json['distance'] as num?)?.toDouble() ?? 0,
      durationSeconds: (json['duration'] as num?)?.toDouble() ?? 0,
      path: path,
      steps: steps,
    );
  }
}

class NavigationStep {
  NavigationStep({
    required this.distanceMeters,
    required this.durationSeconds,
    required this.instruction,
    required this.roadName,
    required this.type,
    required this.modifier,
    required this.maneuverLocation,
  });

  final double distanceMeters;
  final double durationSeconds;
  final String instruction;
  final String roadName;
  final String type;
  final String modifier;
  final LatLng maneuverLocation;

  factory NavigationStep.fromJson(Map<String, dynamic> json) {
    final maneuver = json['maneuver'] as Map<String, dynamic>? ?? const {};
    final type = (maneuver['type'] ?? '').toString();
    final modifier = (maneuver['modifier'] ?? '').toString();
    final roadName = (json['name'] ?? '').toString();
    final rawLocation = maneuver['location'] as List<dynamic>? ?? const [];
    final lon = (rawLocation.elementAtOrNull(0) as num?)?.toDouble() ?? 0;
    final lat = (rawLocation.elementAtOrNull(1) as num?)?.toDouble() ?? 0;

    return NavigationStep(
      distanceMeters: (json['distance'] as num?)?.toDouble() ?? 0,
      durationSeconds: (json['duration'] as num?)?.toDouble() ?? 0,
      instruction: _buildInstruction(type, modifier, roadName),
      roadName: roadName,
      type: type,
      modifier: modifier,
      maneuverLocation: LatLng(lat, lon),
    );
  }
}

String _buildInstruction(String type, String modifier, String roadName) {
  final direction = switch (modifier) {
    'left' => 'left',
    'right' => 'right',
    'slight left' => 'slightly left',
    'slight right' => 'slightly right',
    'sharp left' => 'sharply left',
    'sharp right' => 'sharply right',
    'straight' => 'straight',
    'uturn' => 'make a U-turn',
    _ => '',
  };

  final onRoad = roadName.isEmpty ? '' : ' onto $roadName';

  return switch (type) {
    'depart' =>
      roadName.isEmpty ? 'Head toward the destination' : 'Depart via $roadName',
    'arrive' => 'Arrive at the charging station',
    'turn' =>
      direction == 'straight'
          ? 'Continue$onRoad'
          : 'Turn ${direction.isEmpty ? '' : direction}$onRoad'.trim(),
    'new name' =>
      roadName.isEmpty ? 'Continue ahead' : 'Continue onto $roadName',
    'continue' => roadName.isEmpty ? 'Continue ahead' : 'Continue on $roadName',
    'merge' => roadName.isEmpty ? 'Merge ahead' : 'Merge onto $roadName',
    'fork' =>
      direction.isEmpty ? 'Keep at the fork' : 'Keep $direction at the fork',
    'roundabout' =>
      'Enter the roundabout${roadName.isEmpty ? '' : ' toward $roadName'}',
    'rotary' =>
      'Enter the rotary${roadName.isEmpty ? '' : ' toward $roadName'}',
    'end of road' =>
      direction.isEmpty
          ? 'At the end of the road, continue'
          : 'At the end of the road, turn $direction',
    'use lane' =>
      direction.isEmpty ? 'Use the indicated lane' : 'Use the $direction lane',
    'notification' => roadName.isEmpty ? 'Continue' : 'Continue on $roadName',
    _ => roadName.isEmpty ? 'Continue' : 'Continue on $roadName',
  };
}

class NavigationApi {
  static const _baseUrl = 'https://router.project-osrm.org';

  static Future<NavigationRouteResponse> fetchRoutes({
    required LatLng origin,
    required LatLng destination,
  }) async {
    final coordinates =
        '${origin.longitude},${origin.latitude};${destination.longitude},${destination.latitude}';
    final uri = Uri.parse(
      '$_baseUrl/route/v1/driving/$coordinates'
      '?alternatives=true'
      '&steps=true'
      '&overview=full'
      '&geometries=geojson'
      '&annotations=false',
    );
    final response = await http.get(
      uri,
      headers: const {'Accept': 'application/json'},
    );
    if (response.statusCode != 200) {
      throw Exception('Routing service returned ${response.statusCode}');
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    if ((json['code'] ?? '').toString() != 'Ok') {
      throw Exception((json['message'] ?? 'Unable to build route').toString());
    }
    final parsed = NavigationRouteResponse.fromJson(json);
    if (parsed.routes.isEmpty) {
      throw Exception('No route available for this station');
    }
    return parsed;
  }
}
