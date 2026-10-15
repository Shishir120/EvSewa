import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../config.dart';
import '../models/station.dart';

class StationsController extends ChangeNotifier {
  StationsController() {
    _connectSocket();
  }

  final List<Station> _stations = [];
  final List<Station> _allStations = [];
  final Map<int, StationSnapshot> _snapshots = {};
  bool _loading = false;
  String? _error;
  bool _usingFallback = false;
  Position? _lastPosition;
  bool _positionResolved = false;
  String _filterMode = 'nearest';
  WebSocketChannel? _channel;
  StreamSubscription? _subscription;

  List<Station> get stations => List.unmodifiable(_stations);
  List<Station> get allStations => List.unmodifiable(_allStations);
  Map<int, StationSnapshot> get snapshots => Map.unmodifiable(_snapshots);
  bool get loading => _loading;
  String? get error => _error;
  bool get usingFallback => _usingFallback;
  Position? get lastPosition => _lastPosition;
  String get filterMode => _filterMode;

  Future<void> loadStations() async {
    await loadNearbyWithFallback();
  }

  Future<void> loadAllStations() async {
    try {
      final response = await http.get(Uri.parse('$apiBaseUrl/stations'));
      if (response.statusCode != 200) {
        return;
      }
      final data = jsonDecode(response.body) as List<dynamic>;
      _allStations
        ..clear()
        ..addAll(data.map((e) => Station.fromJson(e as Map<String, dynamic>)));
      notifyListeners();
    } catch (_) {}
  }

  Future<void> loadNearbyWithFallback() async {
    _setLoading(true);
    _error = null;
    try {
      if (_filterMode == 'availability') {
        await _loadOpenStations();
        _usingFallback = false;
      } else {
        if (!_positionResolved) {
          _lastPosition = await _getPosition();
          _positionResolved = true;
        }
        final position = _lastPosition;
        if (position != null) {
          await _loadNearby(position.latitude, position.longitude);
          _usingFallback = false;
        } else {
          await _loadOpenStations();
          _usingFallback = true;
        }
      }
      if (_allStations.isEmpty) {
        await loadAllStations();
      }
    } catch (e) {
      await _loadOpenStations();
      _usingFallback = true;
    }
  }

  Future<void> setFilterMode(String mode) async {
    _filterMode = mode;
    await loadNearbyWithFallback();
  }

  Future<void> _loadNearby(double lat, double lng) async {
    final uri = Uri.parse(
      '$apiBaseUrl/stations/nearby?lat=$lat&lng=$lng&limit=50',
    );
    final response = await http.get(uri);
    if (response.statusCode != 200) {
      throw Exception('Failed to load nearby stations');
    }
    final data = jsonDecode(response.body) as List<dynamic>;
    _stations
      ..clear()
      ..addAll(data.map((e) => Station.fromJson(e as Map<String, dynamic>)));
    _setLoading(false);
  }

  Future<void> _loadOpenStations() async {
    final uri = Uri.parse('$apiBaseUrl/stations/open?limit=50');
    final response = await http.get(uri);
    if (response.statusCode != 200) {
      throw Exception('Failed to load open stations');
    }
    final data = jsonDecode(response.body) as List<dynamic>;
    _stations
      ..clear()
      ..addAll(data.map((e) => Station.fromJson(e as Map<String, dynamic>)));
    _setLoading(false);
  }

  Future<Position?> _getPosition() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) return null;

    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      return null;
    }
    return Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.high,
    );
  }

  void _connectSocket() {
    _channel?.sink.close();
    _channel = WebSocketChannel.connect(Uri.parse('$wsBaseUrl/ws/stations'));
    _subscription = _channel!.stream.listen(
      (event) {
        try {
          final payload = jsonDecode(event as String) as Map<String, dynamic>;
          final stations = payload['stations'] as List<dynamic>? ?? [];
          for (final item in stations) {
            final snapshot =
                StationSnapshot.fromJson(item as Map<String, dynamic>);
            _snapshots[snapshot.stationId] = snapshot;
            _applyLiveStationSummary(snapshot);
          }
          notifyListeners();
        } catch (_) {}
      },
      onError: (_) {},
      onDone: () {},
    );
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _channel?.sink.close();
    super.dispose();
  }

  void _setLoading(bool value) {
    _loading = value;
    notifyListeners();
  }

  void _applyLiveStationSummary(StationSnapshot snapshot) {
    if (snapshot.avgRating == null && snapshot.reviewCount == null) {
      return;
    }
    for (int i = 0; i < _stations.length; i++) {
      final station = _stations[i];
      if (station.id != snapshot.stationId) continue;
      _stations[i] = station.copyWith(
        avgRating: snapshot.avgRating,
        reviewCount: snapshot.reviewCount,
      );
      break;
    }
    for (int i = 0; i < _allStations.length; i++) {
      final station = _allStations[i];
      if (station.id != snapshot.stationId) continue;
      _allStations[i] = station.copyWith(
        avgRating: snapshot.avgRating,
        reviewCount: snapshot.reviewCount,
      );
      break;
    }
  }
}
