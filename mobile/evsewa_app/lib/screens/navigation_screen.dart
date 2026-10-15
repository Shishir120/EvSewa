import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../api/navigation_api.dart';
import '../models/station.dart';
import '../theme.dart';

class NavigationScreen extends StatefulWidget {
  const NavigationScreen({
    super.key,
    required this.station,
    this.initialPosition,
  });

  final Station station;
  final Position? initialPosition;

  @override
  State<NavigationScreen> createState() => _NavigationScreenState();
}

class _NavigationScreenState extends State<NavigationScreen> {
  static const double _rerouteThresholdMeters = 45;
  static const double _approachThresholdMeters = 140;
  static const double _turnNowThresholdMeters = 32;
  static const double _arrivalThresholdMeters = 35;
  static const double _stationarySpeedThresholdKph = 2.2;
  static const double _stationarySnapToleranceMeters = 10;
  static const double _cameraMoveToleranceMeters = 4;
  static const double _cameraHeadingToleranceDegrees = 12;
  static const double _stepAdvanceBufferMeters = 12;

  final MapController _mapController = MapController();
  final FlutterTts _tts = FlutterTts();

  StreamSubscription<Position>? _positionSubscription;
  Position? _currentPosition;
  NavigationRouteResponse? _routeResponse;
  _MatchedLocation? _matchedLocation;
  LatLng? _lastCameraPoint;
  double? _lastCameraHeading;

  int _selectedRouteIndex = 0;
  int _activeStepIndex = 0;
  double _remainingDistanceMeters = 0;
  double _remainingDurationSeconds = 0;
  double _distanceToNextStepMeters = 0;
  bool _loading = true;
  bool _rerouting = false;
  bool _voiceEnabled = true;
  bool _followMyLocation = true;
  bool _hasCenteredRoute = false;
  bool _hasArrived = false;
  bool _arrivalDialogVisible = false;
  bool _stepsExpanded = false;
  String? _error;
  DateTime _lastRerouteAt = DateTime.fromMillisecondsSinceEpoch(0);
  int? _lastApproachSpokenIndex;
  int? _lastTurnNowSpokenIndex;

  @override
  void initState() {
    super.initState();
    _currentPosition = widget.initialPosition;
    _configureTts();
    _bootstrap();
  }

  @override
  void dispose() {
    _positionSubscription?.cancel();
    _tts.stop();
    super.dispose();
  }

  Future<void> _configureTts() async {
    await _tts.setLanguage('en-US');
    await _tts.setSpeechRate(0.47);
    await _tts.setVolume(1.0);
    await _tts.setPitch(1.0);
    await _tts.awaitSpeakCompletion(false);
  }

  Future<void> _bootstrap() async {
    setState(() {
      _loading = true;
      _rerouting = false;
      _error = null;
      _hasArrived = false;
      _arrivalDialogVisible = false;
    });

    try {
      final position = await _resolvePosition();
      if (!mounted) return;
      setState(() {
        _currentPosition = position;
      });
      await _loadRoute(position, resetSelection: true, announceRoute: true);
      await _startPositionUpdates();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<Position> _resolvePosition() async {
    if (_currentPosition != null) return _currentPosition!;

    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      throw Exception('Turn on location services to start navigation.');
    }

    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      throw Exception('Location permission is required for navigation.');
    }

    return Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
      ),
    );
  }

  Future<void> _loadRoute(
    Position position, {
    required bool resetSelection,
    required bool announceRoute,
  }) async {
    final response = await NavigationApi.fetchRoutes(
      origin: LatLng(position.latitude, position.longitude),
      destination: LatLng(widget.station.latitude, widget.station.longitude),
    );
    if (!mounted) return;

    final nextIndex = resetSelection
        ? 0
        : _selectedRouteIndex.clamp(0, response.routes.length - 1);

    setState(() {
      _routeResponse = response;
      _selectedRouteIndex = nextIndex;
      _loading = false;
      _rerouting = false;
      _error = null;
      _hasCenteredRoute = false;
      _lastApproachSpokenIndex = null;
      _lastTurnNowSpokenIndex = null;
      _hasArrived = false;
      _arrivalDialogVisible = false;
    });

    _updateGuidance(position, allowReroute: false);

    if (announceRoute) {
      final route = _selectedRoute;
      if (route != null) {
        await _speak(
          'Navigation started. ${_formatDuration(route.durationSeconds)} to ${widget.station.name}.',
        );
      }
    }
  }

  Future<void> _startPositionUpdates() async {
    await _positionSubscription?.cancel();
    _positionSubscription =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.bestForNavigation,
            distanceFilter: 4,
          ),
        ).listen((position) {
          if (!mounted) return;
          setState(() {
            _currentPosition = position;
          });
          _updateGuidance(position);
        });
  }

  Future<void> _refreshRoute() async {
    final currentPosition = await _resolvePosition();
    if (!mounted) return;
    setState(() {
      _currentPosition = currentPosition;
      _loading = true;
      _error = null;
      _rerouting = false;
    });
    try {
      await _loadRoute(
        currentPosition,
        resetSelection: false,
        announceRoute: false,
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _rerouteFrom(Position position) async {
    final now = DateTime.now();
    if (_rerouting || now.difference(_lastRerouteAt).inSeconds < 6) return;
    _lastRerouteAt = now;

    setState(() {
      _rerouting = true;
    });
    await _speak('Recalculating route.');

    try {
      await _loadRoute(position, resetSelection: true, announceRoute: false);
      await _speak('Route updated.');
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _rerouting = false;
      });
    }
  }

  void _updateGuidance(Position position, {bool allowReroute = true}) {
    final route = _selectedRoute;
    if (route == null || route.path.length < 2) return;

    final rawPoint = LatLng(position.latitude, position.longitude);
    final rawMatched = _matchOnRoute(rawPoint, route.path);
    final matched = _stabilizeMatchedLocation(position, rawMatched);
    final activeStepIndex = _resolveStableActiveStepIndex(
      matched.progressMeters,
      route,
    );
    final cumulativeEnd = _cumulativeStepDistance(route, activeStepIndex);
    final distanceToNext = math
        .max(0.0, cumulativeEnd - matched.progressMeters)
        .toDouble();
    final remainingDistance = math
        .max(0.0, route.distanceMeters - matched.progressMeters)
        .toDouble();
    final remainingDuration = route.distanceMeters <= 0
        ? 0.0
        : route.durationSeconds * (remainingDistance / route.distanceMeters);
    final destinationDistance = _distanceMeters(
      rawPoint,
      LatLng(widget.station.latitude, widget.station.longitude),
    );

    if (mounted) {
      setState(() {
        _matchedLocation = matched;
        _activeStepIndex = activeStepIndex;
        _distanceToNextStepMeters = distanceToNext;
        _remainingDistanceMeters = remainingDistance;
        _remainingDurationSeconds = remainingDuration;
      });
    }

    if (_followMyLocation) {
      _followMatchedLocation(matched, position.heading);
    }

    if (!_hasArrived &&
        remainingDistance <= _arrivalThresholdMeters &&
        destinationDistance <= _arrivalThresholdMeters) {
      _hasArrived = true;
      HapticFeedback.mediumImpact();
      _speak('You have arrived at ${widget.station.name}.');
      _showArrivalSheet();
    }

    final currentStep = _currentGuidanceStep;
    if (currentStep != null && currentStep.type != 'arrive') {
      if (distanceToNext <= _approachThresholdMeters &&
          distanceToNext > _turnNowThresholdMeters &&
          _lastApproachSpokenIndex != activeStepIndex) {
        _lastApproachSpokenIndex = activeStepIndex;
        HapticFeedback.selectionClick();
        _speak(_approachMessage(currentStep, distanceToNext));
      }
      if (distanceToNext <= _turnNowThresholdMeters &&
          _lastTurnNowSpokenIndex != activeStepIndex) {
        _lastTurnNowSpokenIndex = activeStepIndex;
        HapticFeedback.heavyImpact();
        _speak('Now, ${currentStep.instruction.toLowerCase()}.');
      }
    }

    if (allowReroute &&
        rawMatched.distanceFromRouteMeters > _rerouteThresholdMeters) {
      _rerouteFrom(position);
    }
  }

  _MatchedLocation _stabilizeMatchedLocation(
    Position position,
    _MatchedLocation next,
  ) {
    final previous = _matchedLocation;
    if (previous == null) return next;

    final speedKph = math.max(0.0, position.speed * 3.6);
    final snappedDrift = _distanceMeters(
      previous.snappedPoint,
      next.snappedPoint,
    );
    final rawDrift = _distanceMeters(
      LatLng(position.latitude, position.longitude),
      previous.snappedPoint,
    );
    final stationary = speedKph < _stationarySpeedThresholdKph;

    if (stationary &&
        snappedDrift <= _stationarySnapToleranceMeters &&
        rawDrift <= _stationarySnapToleranceMeters * 1.6) {
      return previous.copyWith(
        distanceFromRouteMeters: math.min(
          previous.distanceFromRouteMeters,
          next.distanceFromRouteMeters,
        ),
      );
    }

    final progressDelta = next.progressMeters - previous.progressMeters;
    double stabilizedProgress = next.progressMeters;
    if (progressDelta < 0 && progressDelta.abs() < 18) {
      stabilizedProgress = previous.progressMeters;
    } else if (progressDelta.abs() < 16) {
      stabilizedProgress =
          previous.progressMeters + (progressDelta * (stationary ? 0.2 : 0.45));
    }
    if (stabilizedProgress < previous.progressMeters && stationary) {
      stabilizedProgress = previous.progressMeters;
    }

    final smoothedPoint = snappedDrift <= _stationarySnapToleranceMeters
        ? _interpolatePoint(previous.snappedPoint, next.snappedPoint, 0.25)
        : _interpolatePoint(previous.snappedPoint, next.snappedPoint, 0.55);

    return next.copyWith(
      snappedPoint: smoothedPoint,
      progressMeters: stabilizedProgress,
      bearing: stationary ? previous.bearing : next.bearing,
    );
  }

  void _followMatchedLocation(_MatchedLocation matched, double heading) {
    final normalizedHeading = heading.isNaN ? matched.bearing : heading;
    final lastPoint = _lastCameraPoint;
    final lastHeading = _lastCameraHeading;
    if (lastPoint != null &&
        _distanceMeters(lastPoint, matched.snappedPoint) <
            _cameraMoveToleranceMeters &&
        lastHeading != null &&
        _headingDelta(lastHeading, normalizedHeading) <
            _cameraHeadingToleranceDegrees) {
      return;
    }

    _lastCameraPoint = matched.snappedPoint;
    _lastCameraHeading = normalizedHeading;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _mapController.moveAndRotate(
        matched.snappedPoint,
        17.2,
        normalizedHeading,
      );
    });
  }

  Future<void> _showArrivalSheet() async {
    if (!mounted || _arrivalDialogVisible) return;
    _arrivalDialogVisible = true;
    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) {
        return Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Arrived at destination',
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Text(widget.station.name),
              const SizedBox(height: 4),
              Text(
                widget.station.address.isEmpty
                    ? widget.station.location
                    : widget.station.address,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppTheme.mutedOf(context),
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Finish navigation'),
                ),
              ),
            ],
          ),
        );
      },
    );
    _arrivalDialogVisible = false;
  }

  Future<void> _speak(String text) async {
    if (!_voiceEnabled) return;
    await _tts.stop();
    await _tts.speak(text);
  }

  void _fitToRoute() {
    final selectedRoute = _selectedRoute;
    final currentPosition = _currentPosition;
    if (selectedRoute == null ||
        currentPosition == null ||
        selectedRoute.path.isEmpty) {
      return;
    }

    final points = <LatLng>[
      LatLng(currentPosition.latitude, currentPosition.longitude),
      ...selectedRoute.path,
    ];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _mapController.fitCamera(
        CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(points),
          padding: EdgeInsets.fromLTRB(56, 110, 56, _stepsExpanded ? 340 : 180),
        ),
      );
    });
  }

  NavigationRouteOption? get _selectedRoute {
    final response = _routeResponse;
    if (response == null || response.routes.isEmpty) return null;
    return response.routes[_selectedRouteIndex];
  }

  NavigationStep? get _currentGuidanceStep {
    final route = _selectedRoute;
    if (route == null || route.steps.isEmpty) return null;
    return route.steps[_activeStepIndex.clamp(0, route.steps.length - 1)];
  }

  @override
  Widget build(BuildContext context) {
    final currentPosition = _currentPosition;
    final selectedRoute = _selectedRoute;
    final matched = _matchedLocation;
    final destination = LatLng(
      widget.station.latitude,
      widget.station.longitude,
    );
    final mapCenter =
        matched?.snappedPoint ??
        (currentPosition != null
            ? LatLng(currentPosition.latitude, currentPosition.longitude)
            : destination);

    if (!_hasCenteredRoute &&
        !_loading &&
        selectedRoute != null &&
        currentPosition != null) {
      _hasCenteredRoute = true;
      _fitToRoute();
    }

    final speedKph = math
        .max(0.0, (currentPosition?.speed ?? 0) * 3.6)
        .toDouble();
    final onRoute = matched == null
        ? true
        : matched.distanceFromRouteMeters <= _rerouteThresholdMeters;

    return Scaffold(
      body: Stack(
        children: [
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: mapCenter,
              initialZoom: 16,
              onPositionChanged: (camera, hasGesture) {
                if (hasGesture && _followMyLocation) {
                  setState(() {
                    _followMyLocation = false;
                  });
                }
              },
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.evsewa.app',
              ),
              if (_routeResponse != null)
                PolylineLayer(
                  polylines: [
                    for (int i = 0; i < _routeResponse!.routes.length; i++)
                      Polyline(
                        points: _routeResponse!.routes[i].path,
                        strokeWidth: i == _selectedRouteIndex ? 7 : 4,
                        color: i == _selectedRouteIndex
                            ? AppTheme.primary
                            : AppTheme.primary.withValues(alpha: 0.25),
                      ),
                  ],
                ),
              MarkerLayer(
                markers: [
                  if (matched != null)
                    Marker(
                      point: matched.snappedPoint,
                      width: 62,
                      height: 62,
                      child: _VehicleMarker(
                        heading: currentPosition?.heading ?? matched.bearing,
                        onRoute: onRoute,
                      ),
                    ),
                  Marker(
                    point: destination,
                    width: 48,
                    height: 48,
                    child: Container(
                      decoration: BoxDecoration(
                        color: const Color(0xFFD32F2F),
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.18),
                            blurRadius: 14,
                            offset: const Offset(0, 6),
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.ev_station,
                        color: Colors.white,
                        size: 24,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),

          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  _TopBar(
                    station: widget.station,
                    voiceEnabled: _voiceEnabled,
                    followMyLocation: _followMyLocation,
                    onBack: () => Navigator.of(context).pop(),
                    onRefresh: _refreshRoute,
                    onToggleVoice: () {
                      setState(() {
                        _voiceEnabled = !_voiceEnabled;
                      });
                      if (!_voiceEnabled) {
                        _tts.stop();
                      }
                    },
                    onToggleFollow: () {
                      setState(() {
                        _followMyLocation = true;
                      });
                      final matchedLocation = _matchedLocation;
                      if (matchedLocation != null) {
                        _followMatchedLocation(
                          matchedLocation,
                          currentPosition?.heading ?? matchedLocation.bearing,
                        );
                      }
                    },
                  ),
                  const SizedBox(height: 12),
                  if (!_loading && _error == null && selectedRoute != null)
                    _TurnBanner(
                      step: _currentGuidanceStep,
                      distanceToStepMeters: _distanceToNextStepMeters,
                      remainingDistanceMeters: _remainingDistanceMeters,
                      remainingDurationSeconds: _remainingDurationSeconds,
                      speedKph: speedKph,
                      onRoute: onRoute,
                      rerouting: _rerouting,
                    ),
                  const Spacer(),
                  if (_loading)
                    const _FloatingStatusCard(child: _LoadingState())
                  else if (_error != null)
                    _FloatingStatusCard(
                      child: _ErrorState(message: _error!, onRetry: _bootstrap),
                    )
                  else if (selectedRoute != null)
                    _NavigationPanel(
                      station: widget.station,
                      routes: _routeResponse!.routes,
                      selectedRouteIndex: _selectedRouteIndex,
                      activeStepIndex: _activeStepIndex,
                      expanded: _stepsExpanded,
                      onToggleExpanded: () {
                        setState(() {
                          _stepsExpanded = !_stepsExpanded;
                        });
                        if (!_stepsExpanded) {
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) _fitToRoute();
                          });
                        }
                      },
                      onRouteSelected: (index) {
                        setState(() {
                          _selectedRouteIndex = index;
                          _activeStepIndex = 0;
                          _distanceToNextStepMeters = 0;
                          _lastApproachSpokenIndex = null;
                          _lastTurnNowSpokenIndex = null;
                          _hasCenteredRoute = false;
                        });
                        final position = _currentPosition;
                        if (position != null) {
                          _updateGuidance(position, allowReroute: false);
                        }
                      },
                    ),
                ],
              ),
            ),
          ),
          Positioned(
            right: 16,
            bottom: _stepsExpanded ? 352 : 108,
            child: FloatingActionButton.small(
              heroTag: 'recenter_route',
              backgroundColor: Theme.of(context).colorScheme.surface,
              onPressed: () {
                setState(() {
                  _followMyLocation = true;
                });
                _fitToRoute();
              },
              child: Icon(
                _followMyLocation ? Icons.gps_fixed : Icons.gps_not_fixed,
              ),
            ),
          ),
        ],
      ),
    );
  }

  int _resolveStableActiveStepIndex(
    double progressMeters,
    NavigationRouteOption route,
  ) {
    if (route.steps.isEmpty) return 0;

    final rawIndex = _resolveActiveStepIndex(progressMeters, route);
    final currentIndex = _activeStepIndex.clamp(0, route.steps.length - 1);
    if (rawIndex > currentIndex) {
      final currentEnd = _cumulativeStepDistance(route, currentIndex);
      if (progressMeters + _stepAdvanceBufferMeters < currentEnd) {
        return currentIndex;
      }
    }
    if (rawIndex < currentIndex) {
      final currentStart = currentIndex == 0
          ? 0.0
          : _cumulativeStepDistance(route, currentIndex - 1);
      if (progressMeters > currentStart - _stepAdvanceBufferMeters) {
        return currentIndex;
      }
    }
    return rawIndex;
  }

  double _headingDelta(double a, double b) {
    final diff = (a - b).abs() % 360;
    return diff > 180 ? 360 - diff : diff;
  }

  int _resolveActiveStepIndex(
    double progressMeters,
    NavigationRouteOption route,
  ) {
    double cumulative = 0;
    for (int i = 0; i < route.steps.length; i++) {
      cumulative += route.steps[i].distanceMeters;
      if (progressMeters <= cumulative) {
        return i;
      }
    }
    return math.max(0, route.steps.length - 1);
  }

  double _cumulativeStepDistance(NavigationRouteOption route, int index) {
    double total = 0;
    for (int i = 0; i <= index && i < route.steps.length; i++) {
      total += route.steps[i].distanceMeters;
    }
    return total;
  }

  String _approachMessage(NavigationStep step, double meters) {
    final prefix = meters >= 100
        ? 'In ${meters.round()} meters,'
        : 'Coming up,';
    return '$prefix ${step.instruction.toLowerCase()}.';
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.station,
    required this.voiceEnabled,
    required this.followMyLocation,
    required this.onBack,
    required this.onRefresh,
    required this.onToggleVoice,
    required this.onToggleFollow,
  });

  final Station station;
  final bool voiceEnabled;
  final bool followMyLocation;
  final VoidCallback onBack;
  final VoidCallback onRefresh;
  final VoidCallback onToggleVoice;
  final VoidCallback onToggleFollow;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.95),
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        children: [
          IconButton(onPressed: onBack, icon: const Icon(Icons.arrow_back)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  station.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  station.location,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppTheme.mutedOf(context),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: onToggleFollow,
            icon: Icon(
              followMyLocation ? Icons.center_focus_strong : Icons.pan_tool_alt,
            ),
          ),
          IconButton(
            onPressed: onToggleVoice,
            icon: Icon(voiceEnabled ? Icons.volume_up : Icons.volume_off),
          ),
          IconButton(onPressed: onRefresh, icon: const Icon(Icons.refresh)),
        ],
      ),
    );
  }
}

class _TurnBanner extends StatelessWidget {
  const _TurnBanner({
    required this.step,
    required this.distanceToStepMeters,
    required this.remainingDistanceMeters,
    required this.remainingDurationSeconds,
    required this.speedKph,
    required this.onRoute,
    required this.rerouting,
  });

  final NavigationStep? step;
  final double distanceToStepMeters;
  final double remainingDistanceMeters;
  final double remainingDurationSeconds;
  final double speedKph;
  final bool onRoute;
  final bool rerouting;

  @override
  Widget build(BuildContext context) {
    final instruction = rerouting
        ? 'Recalculating route...'
        : step == null
        ? 'Preparing guidance...'
        : step!.type == 'arrive'
        ? 'Destination ahead'
        : step!.instruction;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.1),
            blurRadius: 20,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppTheme.primary.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(
              step == null ? Icons.route : _stepIcon(step!),
              color: AppTheme.primary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  instruction,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Text(
                  step == null || step!.type == 'arrive'
                      ? '${speedKph.round()} km/h'
                      : '${_formatDistance(distanceToStepMeters)} ahead   ${speedKph.round()} km/h',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppTheme.mutedOf(context),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          if (rerouting)
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Icon(
              onRoute ? Icons.check_circle : Icons.route,
              size: 18,
              color: onRoute
                  ? const Color(0xFF027A48)
                  : const Color(0xFFB54708),
            ),
        ],
      ),
    );
  }
}

class _VehicleMarker extends StatelessWidget {
  const _VehicleMarker({required this.heading, required this.onRoute});

  final double heading;
  final bool onRoute;

  @override
  Widget build(BuildContext context) {
    final radians = (heading * math.pi) / 180;
    return Center(
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: (onRoute ? AppTheme.primary : const Color(0xFFB54708))
                  .withValues(alpha: 0.16),
              shape: BoxShape.circle,
            ),
          ),
          Transform.rotate(
            angle: radians,
            child: Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                border: Border.all(
                  color: onRoute ? AppTheme.primary : const Color(0xFFB54708),
                  width: 3,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.2),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Icon(
                Icons.navigation,
                size: 16,
                color: onRoute ? AppTheme.primary : const Color(0xFFB54708),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NavigationPanel extends StatelessWidget {
  const _NavigationPanel({
    required this.station,
    required this.routes,
    required this.selectedRouteIndex,
    required this.activeStepIndex,
    required this.expanded,
    required this.onToggleExpanded,
    required this.onRouteSelected,
  });

  final Station station;
  final List<NavigationRouteOption> routes;
  final int selectedRouteIndex;
  final int activeStepIndex;
  final bool expanded;
  final VoidCallback onToggleExpanded;
  final ValueChanged<int> onRouteSelected;

  @override
  Widget build(BuildContext context) {
    final selectedRoute = routes[selectedRouteIndex];
    final arrival = DateTime.now().add(
      Duration(seconds: selectedRoute.durationSeconds.round()),
    );

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.1),
            blurRadius: 20,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${_formatDuration(selectedRoute.durationSeconds)}  ETA ${_formatClock(arrival)}',
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                onPressed: onToggleExpanded,
                icon: Icon(expanded ? Icons.expand_more : Icons.expand_less),
                tooltip: expanded ? 'Hide steps' : 'Show steps',
              ),
            ],
          ),
          Text(
            _formatDistance(selectedRoute.distanceMeters),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: AppTheme.mutedOf(context),
              fontWeight: FontWeight.w600,
            ),
          ),
          if (expanded) ...[
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: selectedRoute.steps.length,
                separatorBuilder: (context, index) => const SizedBox(height: 8),
                itemBuilder: (context, index) => _StepListTile(
                  index: index,
                  step: selectedRoute.steps[index],
                  active: index == activeStepIndex,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StepListTile extends StatelessWidget {
  const _StepListTile({
    required this.index,
    required this.step,
    required this.active,
  });

  final int index;
  final NavigationStep step;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: active
            ? AppTheme.primary.withValues(alpha: 0.12)
            : Theme.of(context).colorScheme.surface.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(18),
        border: active
            ? Border.all(color: AppTheme.primary.withValues(alpha: 0.3))
            : null,
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? AppTheme.primary : Colors.white,
              shape: BoxShape.circle,
            ),
            child: Text(
              '${index + 1}',
              style: TextStyle(
                color: active ? Colors.white : AppTheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              step.instruction,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            _formatDistance(step.distanceMeters),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: AppTheme.mutedOf(context),
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _FloatingStatusCard extends StatelessWidget {
  const _FloatingStatusCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 28,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: child,
    );
  }
}

class _LoadingState extends StatelessWidget {
  const _LoadingState();

  @override
  Widget build(BuildContext context) {
    return const Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        CircularProgressIndicator(),
        SizedBox(height: 14),
        Text('Building live turn-by-turn navigation...'),
      ],
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.route_outlined, size: 36, color: AppTheme.primary),
        const SizedBox(height: 12),
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: 14),
        ElevatedButton(
          onPressed: onRetry,
          child: const Text('Retry navigation'),
        ),
      ],
    );
  }
}

class _MatchedLocation {
  const _MatchedLocation({
    required this.snappedPoint,
    required this.progressMeters,
    required this.distanceFromRouteMeters,
    required this.bearing,
  });

  final LatLng snappedPoint;
  final double progressMeters;
  final double distanceFromRouteMeters;
  final double bearing;

  _MatchedLocation copyWith({
    LatLng? snappedPoint,
    double? progressMeters,
    double? distanceFromRouteMeters,
    double? bearing,
  }) {
    return _MatchedLocation(
      snappedPoint: snappedPoint ?? this.snappedPoint,
      progressMeters: progressMeters ?? this.progressMeters,
      distanceFromRouteMeters:
          distanceFromRouteMeters ?? this.distanceFromRouteMeters,
      bearing: bearing ?? this.bearing,
    );
  }
}

class _SegmentProjection {
  const _SegmentProjection({required this.t, required this.distanceMeters});

  final double t;
  final double distanceMeters;
}

_MatchedLocation _matchOnRoute(LatLng point, List<LatLng> path) {
  if (path.length < 2) {
    return _MatchedLocation(
      snappedPoint: point,
      progressMeters: 0,
      distanceFromRouteMeters: 0,
      bearing: 0,
    );
  }

  double travelledBeforeSegment = 0;
  double bestProgress = 0;
  double bestDistance = double.infinity;
  LatLng bestPoint = path.first;
  double bestBearing = 0;

  for (int i = 0; i < path.length - 1; i++) {
    final start = path[i];
    final end = path[i + 1];
    final segmentLength = _distanceMeters(start, end);
    final projection = _projectPointToSegment(point, start, end);
    if (projection.distanceMeters < bestDistance) {
      bestDistance = projection.distanceMeters;
      bestProgress = travelledBeforeSegment + (segmentLength * projection.t);
      bestPoint = _interpolatePoint(start, end, projection.t);
      bestBearing = _bearingBetween(start, end);
    }
    travelledBeforeSegment += segmentLength;
  }

  return _MatchedLocation(
    snappedPoint: bestPoint,
    progressMeters: bestProgress,
    distanceFromRouteMeters: bestDistance,
    bearing: bestBearing,
  );
}

_SegmentProjection _projectPointToSegment(
  LatLng point,
  LatLng start,
  LatLng end,
) {
  final meanLat =
      ((point.latitude + start.latitude + end.latitude) / 3) * math.pi / 180;
  final metersPerLat = 111320.0;
  final metersPerLng = 111320.0 * math.cos(meanLat);

  final px = point.longitude * metersPerLng;
  final py = point.latitude * metersPerLat;
  final ax = start.longitude * metersPerLng;
  final ay = start.latitude * metersPerLat;
  final bx = end.longitude * metersPerLng;
  final by = end.latitude * metersPerLat;

  final abx = bx - ax;
  final aby = by - ay;
  final apx = px - ax;
  final apy = py - ay;
  final denominator = (abx * abx) + (aby * aby);
  final rawT = denominator == 0
      ? 0.0
      : ((apx * abx) + (apy * aby)) / denominator;
  final t = rawT.clamp(0.0, 1.0).toDouble();

  final closestX = ax + (abx * t);
  final closestY = ay + (aby * t);
  final dx = px - closestX;
  final dy = py - closestY;

  return _SegmentProjection(
    t: t,
    distanceMeters: math.sqrt((dx * dx) + (dy * dy)),
  );
}

LatLng _interpolatePoint(LatLng start, LatLng end, double t) {
  return LatLng(
    start.latitude + ((end.latitude - start.latitude) * t),
    start.longitude + ((end.longitude - start.longitude) * t),
  );
}

double _bearingBetween(LatLng start, LatLng end) {
  final lat1 = start.latitude * math.pi / 180;
  final lat2 = end.latitude * math.pi / 180;
  final dLon = (end.longitude - start.longitude) * math.pi / 180;
  final y = math.sin(dLon) * math.cos(lat2);
  final x =
      math.cos(lat1) * math.sin(lat2) -
      math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
  final bearing = math.atan2(y, x) * 180 / math.pi;
  return (bearing + 360) % 360;
}

double _distanceMeters(LatLng a, LatLng b) {
  return const Distance().as(LengthUnit.Meter, a, b);
}

String _formatDistance(double meters) {
  if (meters >= 1000) {
    return '${(meters / 1000).toStringAsFixed(meters >= 10000 ? 0 : 1)} km';
  }
  return '${meters.round()} m';
}

String _formatDuration(double seconds) {
  final duration = Duration(seconds: seconds.round());
  if (duration.inHours >= 1) {
    final minutes = duration.inMinutes.remainder(60);
    return '${duration.inHours}h ${minutes}m';
  }
  if (duration.inMinutes >= 1) {
    return '${duration.inMinutes} min';
  }
  return '${duration.inSeconds}s';
}

String _formatClock(DateTime value) {
  final hour = value.hour == 0
      ? 12
      : value.hour > 12
      ? value.hour - 12
      : value.hour;
  final minute = value.minute.toString().padLeft(2, '0');
  final period = value.hour >= 12 ? 'PM' : 'AM';
  return '$hour:$minute $period';
}

IconData _stepIcon(NavigationStep step) {
  if (step.type == 'arrive') return Icons.flag;
  if (step.type == 'roundabout' || step.type == 'rotary') {
    return Icons.roundabout_right;
  }
  return switch (step.modifier) {
    'left' || 'slight left' || 'sharp left' => Icons.turn_left,
    'right' || 'slight right' || 'sharp right' => Icons.turn_right,
    'uturn' => Icons.u_turn_left,
    _ => Icons.straight,
  };
}
