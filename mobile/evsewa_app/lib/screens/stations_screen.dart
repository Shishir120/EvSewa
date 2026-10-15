import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../api/profile_api.dart';
import '../api/vehicles_api.dart';
import '../models/vehicle.dart';
import '../models/profile.dart';
import '../models/reservation.dart';
import '../models/station.dart';
import '../state/auth_controller.dart';
import '../state/stations_controller.dart';
import '../state/user_data_controller.dart';
import '../theme.dart';
import 'station_detail_screen.dart';
import '../widgets/reserve_sheet.dart';
import '../config.dart';
import '../state/notifications.dart';
import 'navigation_screen.dart';

class StationsScreen extends StatefulWidget {
  const StationsScreen({super.key});

  @override
  State<StationsScreen> createState() => _StationsScreenState();
}

class _StationsScreenState extends State<StationsScreen> {
  bool _showMap = false;
  Station? _selectedStation;
  WebSocketChannel? _bookingChannel;
  StreamSubscription? _bookingSubscription;
  final Map<int, int> _bookingPercents = {};
  List<Reservation> _bookings = [];
  bool _loadingBookings = true;
  Vehicle? _primaryVehicle;
  UserProfile? _profile;
  String _searchQuery = '';
  Timer? _ticker;
  DateTime _lastBookingsReloadAt = DateTime.fromMillisecondsSinceEpoch(0);
  UserDataController? _userDataController;
  int _userDataVersion = 0;
  int _nearestVisibleCount = 10;
  int _availableVisibleCount = 10;
  String _selectedPlugType = 'all';

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      context.read<StationsController>().loadStations();
      context.read<StationsController>().loadAllStations();
    });
    _loadBookings();
    _loadVehicle();
    _loadProfile();
    _connectBookingSocket();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = context.read<UserDataController>();
    if (_userDataController == controller) return;
    _userDataController?.removeListener(_handleUserDataChanged);
    _userDataController = controller;
    _userDataVersion = controller.version;
    controller.addListener(_handleUserDataChanged);
  }

  void _handleUserDataChanged() {
    final controller = _userDataController;
    if (controller == null || controller.version == _userDataVersion) return;
    _userDataVersion = controller.version;
    _loadProfile();
    _loadVehicle();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _userDataController?.removeListener(_handleUserDataChanged);
    _bookingSubscription?.cancel();
    _bookingChannel?.sink.close();
    super.dispose();
  }

  void _connectBookingSocket() {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final uri = Uri.parse('$wsBaseUrl/ws/bookings?token=$token');
    _bookingChannel = WebSocketChannel.connect(uri);
    _bookingSubscription = _bookingChannel!.stream.listen(
      (event) {
        try {
          final payload = jsonDecode(event as String) as Map<String, dynamic>;
          final bookings = payload['bookings'] as List<dynamic>? ?? [];
          final serverIds = <int>{};
          final serverStatusById = <int, String>{};
          final serverStartById = <int, String>{};
          final serverEndById = <int, String>{};
          for (final item in bookings) {
            final map = item as Map<String, dynamic>;
            final stationId = map['station_id'] as int?;
            final percent = map['percent'] as int?;
            final reservationId = map['reservation_id'] as int?;
            final status = map['status']?.toString();
            final startTime = map['start_time']?.toString();
            final endTime = map['end_time']?.toString();
            if (stationId != null && percent != null) {
              _bookingPercents[stationId] = percent;
            }
            if (reservationId != null) {
              serverIds.add(reservationId);
              if (status != null) {
                serverStatusById[reservationId] = status;
              }
              if (startTime != null) {
                serverStartById[reservationId] = DateTime.parse(
                  startTime,
                ).toIso8601String();
              }
              if (endTime != null) {
                serverEndById[reservationId] = DateTime.parse(
                  endTime,
                ).toIso8601String();
              }
            }
          }
          _reloadBookingsIfChanged(
            serverIds,
            serverStatusById,
            serverStartById,
            serverEndById,
          );
          if (mounted) setState(() {});
        } catch (_) {}
      },
      onError: (_) {},
      onDone: () {},
    );
  }

  void _reloadBookingsIfChanged(
    Set<int> serverIds,
    Map<int, String> serverStatusById,
    Map<int, String> serverStartById,
    Map<int, String> serverEndById,
  ) {
    if (_loadingBookings) return;
    final now = DateTime.now();
    if (now.difference(_lastBookingsReloadAt).inSeconds < 2) return;

    final localById = <int, Reservation>{
      for (final reservation in _bookings) reservation.id: reservation,
    };
    final localIds = localById.keys.toSet();
    final idsChanged =
        localIds.length != serverIds.length || !localIds.containsAll(serverIds);
    final statusChanged = serverStatusById.entries.any((entry) {
      final local = localById[entry.key];
      if (local == null) return true;
      return local.status != entry.value;
    });
    final startChanged = serverStartById.entries.any((entry) {
      final local = localById[entry.key];
      if (local == null) return true;
      return local.startTime.toIso8601String() != entry.value;
    });
    final endChanged = serverEndById.entries.any((entry) {
      final local = localById[entry.key];
      if (local == null) return true;
      return local.endTime.toIso8601String() != entry.value;
    });
    final hasActiveBooking = serverStartById.keys.any((id) {
      final startRaw = serverStartById[id];
      final endRaw = serverEndById[id];
      if (startRaw == null || endRaw == null) return false;
      final start = DateTime.tryParse(startRaw);
      final end = DateTime.tryParse(endRaw);
      if (start == null || end == null) return false;
      return !start.isAfter(now) && end.isAfter(now);
    });

    if (idsChanged ||
        statusChanged ||
        startChanged ||
        endChanged ||
        hasActiveBooking) {
      _lastBookingsReloadAt = now;
      _loadBookings();
    }
  }

  Future<void> _loadBookings() async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final data = await fetchReservations(token);
    if (!mounted) return;
    setState(() {
      _bookings = data;
      _loadingBookings = false;
    });
  }

  Future<void> _loadVehicle() async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final vehicles = await fetchVehicles(token);
    if (!mounted) return;
    setState(() {
      _primaryVehicle = vehicles.isNotEmpty ? vehicles.first : null;
    });
  }

  Future<void> _loadProfile() async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final profile = await fetchProfile(token);
    if (!mounted) return;
    setState(() {
      _profile = profile;
    });
  }

  @override
  Widget build(BuildContext context) {
    final stationsController = context.watch<StationsController>();
    final auth = context.watch<AuthController>();
    final position = stationsController.lastPosition;
    final distance = const Distance();
    final allStations = stationsController.allStations.isNotEmpty
        ? stationsController.allStations
        : stationsController.stations;
    final name = _profile?.fullName ?? 'Guest';
    final hasUpcoming = _bookings.any(
      (b) => _isUpcomingBooking(b, DateTime.now()),
    );
    final stations = _searchQuery.isEmpty
        ? stationsController.stations
        : stationsController.stations
              .where(
                (s) =>
                    s.name.toLowerCase().contains(_searchQuery.toLowerCase()),
              )
              .toList();
    final plugOptions =
        <String>{'all', ...allStations.expand(_stationConnectorTypes)}.toList()
          ..sort((a, b) {
            if (a == 'all') return -1;
            if (b == 'all') return 1;
            return a.compareTo(b);
          });
    final connectorFilteredStations = _selectedPlugType == 'all'
        ? stations
        : stations
              .where(
                (s) => _stationConnectorTypes(s).contains(_selectedPlugType),
              )
              .toList();
    final isNearestMode = stationsController.filterMode == 'nearest';
    final visibleCount = isNearestMode
        ? _nearestVisibleCount
        : _availableVisibleCount;
    final visibleStations = connectorFilteredStations.length > visibleCount
        ? connectorFilteredStations.take(visibleCount).toList()
        : connectorFilteredStations;
    final mapStations = _searchQuery.isEmpty
        ? allStations
        : allStations
              .where(
                (s) =>
                    s.name.toLowerCase().contains(_searchQuery.toLowerCase()),
              )
              .toList();
    final filteredMapStations = _selectedPlugType == 'all'
        ? mapStations
        : mapStations
              .where(
                (s) => _stationConnectorTypes(s).contains(_selectedPlugType),
              )
              .toList();
    final now = DateTime.now();
    final hasUserBooking = _bookings.any((b) => _blocksNewBooking(b, now));
    final nextBooking = _nextBooking(_bookings);

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 72,
        titleSpacing: 0,
        title: Row(
          children: [
            const SizedBox(width: 8),
            CircleAvatar(
              radius: 16,
              backgroundImage: const AssetImage('assets/logo.png'),
              backgroundColor: Theme.of(context).colorScheme.surface,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Hi, $name',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    'Ready to charge your EV?',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: AppTheme.mutedOf(context),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            onPressed: () async {
              final station = await _showSearchDialog(
                context,
                _searchQuery,
                allStations,
              );
              if (station != null) {
                _openStationDetail(
                  context,
                  station,
                  auth.token,
                  hasUserBooking,
                );
              }
            },
            icon: const Icon(Icons.search),
          ),
          Stack(
            children: [
              IconButton(
                onPressed: () => _showNotificationsSheet(context),
                icon: const Icon(Icons.notifications_none),
              ),
              if (hasUpcoming)
                Positioned(
                  right: 10,
                  top: 10,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: Color(0xFFD92D20),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
          IconButton(
            onPressed: () => setState(() => _showMap = !_showMap),
            icon: Icon(_showMap ? Icons.list : Icons.map),
          ),
        ],
      ),
      body: Column(
        children: [
          _FilterBar(
            selected: stationsController.filterMode,
            onChange: (value) {
              setState(() {
                if (value == 'nearest') {
                  _nearestVisibleCount = 10;
                } else if (value == 'availability') {
                  _availableVisibleCount = 10;
                }
              });
              stationsController.setFilterMode(value);
            },
          ),
          _ConnectorFilterBar(
            options: plugOptions,
            selected: _selectedPlugType,
            onChange: (value) {
              setState(() {
                _selectedPlugType = value;
                _nearestVisibleCount = 10;
                _availableVisibleCount = 10;
              });
            },
          ),
          if (stationsController.loading)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else
            Expanded(
              child: _showMap
                  ? Stack(
                      children: [
                        _MapView(
                          position: position,
                          stations: filteredMapStations,
                          snapshots: stationsController.snapshots,
                          selectedStationId: _selectedStation?.id,
                          onStationTap: (station) {
                            setState(() {
                              _selectedStation = station;
                            });
                          },
                        ),
                        if (_selectedStation != null)
                          Positioned(
                            left: 16,
                            right: 16,
                            bottom: 16,
                            child: _MapSelectionCard(
                              station: _selectedStation!,
                              snapshot: stationsController
                                  .snapshots[_selectedStation!.id],
                              livePercent:
                                  _bookingPercents[_selectedStation!.id] ??
                                  stationsController
                                      .snapshots[_selectedStation!.id]
                                      ?.activeChargePercent,
                              hideQueueForUser: _shouldHideQueueForStation(
                                _bookings,
                                _selectedStation!.id,
                                DateTime.now(),
                              ),
                              hasUserBooking: hasUserBooking,
                              onView: () => _openStationDetail(
                                context,
                                _selectedStation!,
                                auth.token,
                                hasUserBooking,
                              ),
                              onReserve: hasUserBooking
                                  ? null
                                  : () {
                                      final token = auth.token;
                                      if (token == null) return;
                                      final snapshot = stationsController
                                          .snapshots[_selectedStation!.id];
                                      final packed = snapshot?.packed ?? false;
                                      showModalBottomSheet<bool>(
                                        context: context,
                                        isScrollControlled: true,
                                        shape: const RoundedRectangleBorder(
                                          borderRadius: BorderRadius.vertical(
                                            top: Radius.circular(24),
                                          ),
                                        ),
                                        builder: (context) => ReserveSheet(
                                          station: _selectedStation!,
                                          token: token,
                                          stationPacked: packed,
                                          livePorts:
                                              snapshot?.ports ?? const [],
                                        ),
                                      ).then((success) async {
                                        if (success == true && mounted) {
                                          context
                                              .read<UserDataController>()
                                              .markUpdated();
                                          await _loadBookings();
                                        }
                                      });
                                    },
                            ),
                          ),
                      ],
                    )
                  : RefreshIndicator(
                      onRefresh: () async {
                        await stationsController.loadStations();
                        await _loadBookings();
                      },
                      child: ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          _HomeHero(
                            vehicle: _primaryVehicle,
                            profile: _profile,
                          ),
                          const SizedBox(height: 16),
                          if (_loadingBookings) ...[
                            const LinearProgressIndicator(minHeight: 3),
                            const SizedBox(height: 16),
                          ] else if (_bookings.isNotEmpty) ...[
                            _SectionHeader(
                              title: 'My Bookings',
                              trailing: TextButton(
                                onPressed: () {},
                                child: const Text('Reserved'),
                              ),
                            ),
                            _BookingPreview(
                              booking: nextBooking,
                              stations: allStations,
                              token: auth.token,
                              onActiveTap: (station) => _openStationDetail(
                                context,
                                station,
                                auth.token,
                                hasUserBooking,
                              ),
                            ),
                            const SizedBox(height: 16),
                          ],
                          _SectionHeader(
                            title: 'Chargers Nearby',
                            trailing: TextButton(
                              onPressed: () => setState(() => _showMap = true),
                              child: const Text('Show Maps'),
                            ),
                          ),
                          SizedBox(
                            height: 180,
                            child: _MapPreview(
                              position: position,
                              stations: mapStations,
                              snapshots: stationsController.snapshots,
                              onTap: () => setState(() => _showMap = true),
                            ),
                          ),
                          const SizedBox(height: 16),
                          _SectionHeader(
                            title: 'Recent Sessions',
                            trailing: TextButton(
                              onPressed: () {},
                              child: const Text('Show More'),
                            ),
                          ),
                          ..._recentSessions(context, _bookings, allStations)
                              .map(
                                (widget) => Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: widget,
                                ),
                              )
                              .toList(),
                          const SizedBox(height: 8),
                          _SectionHeader(
                            title: 'Stations',
                            trailing: const SizedBox.shrink(),
                          ),
                          const SizedBox(height: 8),
                          ...visibleStations.map((station) {
                            final snapshot =
                                stationsController.snapshots[station.id];
                            final packed = snapshot?.packed ?? false;
                            final queuedCount = snapshot?.queuedCount ?? 0;
                            final nextFree =
                                snapshot?.nextSlotFreeInMinutes ?? 0;
                            double? distanceKm;
                            if (position != null) {
                              distanceKm = distance.as(
                                LengthUnit.Kilometer,
                                LatLng(position.latitude, position.longitude),
                                LatLng(station.latitude, station.longitude),
                              );
                            }
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 14),
                              child: Column(
                                children: [
                                  if (stationsController.usingFallback &&
                                      station ==
                                          stationsController.stations.first)
                                    _FallbackBanner(),
                                  _StationCard(
                                    station: station,
                                    packed: packed,
                                    paused: snapshot?.paused ?? false,
                                    availablePorts:
                                        snapshot?.availableChargers ??
                                        station.numChargers,
                                    queuedCount: queuedCount,
                                    nextFreeMinutes: nextFree,
                                    livePercent: snapshot?.activeChargePercent,
                                    distanceKm: distanceKm,
                                    hideQueueForUser:
                                        _shouldHideQueueForStation(
                                          _bookings,
                                          station.id,
                                          DateTime.now(),
                                        ),
                                    hasUserBooking: hasUserBooking,
                                    onView: () => _openStationDetail(
                                      context,
                                      station,
                                      auth.token,
                                      hasUserBooking,
                                    ),
                                    onReserve: hasUserBooking
                                        ? null
                                        : () {
                                            final token = auth.token;
                                            if (token == null) return;
                                            showModalBottomSheet<bool>(
                                              context: context,
                                              isScrollControlled: true,
                                              shape:
                                                  const RoundedRectangleBorder(
                                                    borderRadius:
                                                        BorderRadius.vertical(
                                                          top: Radius.circular(
                                                            24,
                                                          ),
                                                        ),
                                                  ),
                                              builder: (context) =>
                                                  ReserveSheet(
                                                    station: station,
                                                    token: token,
                                                    stationPacked: packed,
                                                    livePorts:
                                                        snapshot?.ports ??
                                                        const [],
                                                  ),
                                            ).then((success) async {
                                              if (success == true && mounted) {
                                                context
                                                    .read<UserDataController>()
                                                    .markUpdated();
                                                ScaffoldMessenger.of(
                                                  context,
                                                ).showSnackBar(
                                                  const SnackBar(
                                                    content: Text(
                                                      'Reservation confirmed',
                                                    ),
                                                  ),
                                                );
                                                await _loadBookings();
                                              }
                                            });
                                          },
                                  ),
                                ],
                              ),
                            );
                          }).toList(),
                          if (stations.length > visibleCount)
                            Padding(
                              padding: const EdgeInsets.only(
                                top: 4,
                                bottom: 12,
                              ),
                              child: Center(
                                child: OutlinedButton(
                                  onPressed: () {
                                    setState(() {
                                      if (isNearestMode) {
                                        _nearestVisibleCount += 10;
                                      } else {
                                        _availableVisibleCount += 10;
                                      }
                                    });
                                  },
                                  child: const Text('Show More'),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
        ],
      ),
    );
  }
}

class _FallbackBanner extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF3A2B12)
            : const Color(0xFFFFF4E5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(Icons.location_off, color: Color(0xFFB54708)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Location not available. Showing open stations.',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: const Color(0xFFB54708)),
            ),
          ),
        ],
      ),
    );
  }
}

void _openStationDetail(
  BuildContext context,
  Station station,
  String? token,
  bool hasUserBooking,
) {
  Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => StationDetailScreen(
        station: station,
        token: token,
        hasUserBooking: hasUserBooking,
      ),
    ),
  );
}

Future<void> _openDirections(BuildContext context, Station station) async {
  await Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => NavigationScreen(station: station)));
}

Future<void> _showNotificationsSheet(BuildContext context) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (context) => StatefulBuilder(
      builder: (context, setSheetState) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: FutureBuilder<List<StoredNotificationItem>>(
              future: NotificationService.getInboxItems(),
              builder: (context, snapshot) {
                final items = snapshot.data ?? const <StoredNotificationItem>[];
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Notifications',
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        if (items.isNotEmpty)
                          TextButton(
                            onPressed: () async {
                              await NotificationService.clearInbox();
                              setSheetState(() {});
                            },
                            child: const Text('Clear all'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Booking reminders and updates are stored here until you clear them.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: AppTheme.mutedOf(context),
                      ),
                    ),
                    const SizedBox(height: 16),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.notification_add_outlined),
                      title: const Text('Send test notification'),
                      subtitle: const Text(
                        'Check the notification bar right away',
                      ),
                      onTap: () async {
                        await NotificationService.showTestNotification();
                        setSheetState(() {});
                      },
                    ),
                    const SizedBox(height: 12),
                    Flexible(
                      child: items.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.only(bottom: 20),
                              child: Text(
                                'No saved notifications yet.',
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                            )
                          : ListView.separated(
                              shrinkWrap: true,
                              itemCount: items.length,
                              separatorBuilder: (context, index) =>
                                  const Divider(height: 1),
                              itemBuilder: (context, index) {
                                final item = items[index];
                                final timestamp =
                                    DateTime.fromMillisecondsSinceEpoch(
                                      item.timestampMillis,
                                    );
                                return ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: const Icon(
                                    Icons.notifications_active_outlined,
                                  ),
                                  title: Text(item.title),
                                  subtitle: Text(
                                    '${item.body}\n${_formatDateTime(timestamp)}',
                                  ),
                                  isThreeLine: true,
                                  trailing: IconButton(
                                    onPressed: () async {
                                      await NotificationService.clearInboxItem(
                                        item.id,
                                      );
                                      setSheetState(() {});
                                    },
                                    icon: const Icon(Icons.close),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    ),
  );
}

Future<Station?> _showSearchDialog(
  BuildContext context,
  String current,
  List<Station> stations,
) async {
  final controller = TextEditingController(text: current);
  return showModalBottomSheet<Station>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (context) {
      return StatefulBuilder(
        builder: (context, setSheetState) {
          final query = controller.text.trim();
          final filtered = query.isEmpty
              ? stations
              : stations
                    .where(
                      (s) => s.name.toLowerCase().contains(query.toLowerCase()),
                    )
                    .toList();
          return Padding(
            padding: EdgeInsets.only(
              left: 16,
              right: 16,
              top: 16,
              bottom: MediaQuery.of(context).viewInsets.bottom + 16,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: controller,
                        autofocus: true,
                        onChanged: (_) => setSheetState(() {}),
                        decoration: InputDecoration(
                          hintText: 'Search station',
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: query.isEmpty
                              ? null
                              : IconButton(
                                  onPressed: () {
                                    controller.clear();
                                    setSheetState(() {});
                                  },
                                  icon: const Icon(Icons.clear),
                                ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Close'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: filtered.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.all(24),
                          child: Text('No stations found'),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) =>
                              const Divider(height: 16),
                          itemBuilder: (context, index) {
                            final station = filtered[index];
                            final baseStyle = Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(fontWeight: FontWeight.w600);
                            final highlightStyle = baseStyle?.copyWith(
                              color: AppTheme.primary,
                            );
                            return ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: _highlightMatch(
                                station.name,
                                query,
                                baseStyle,
                                highlightStyle,
                              ),
                              subtitle: Text(
                                station.location,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () => Navigator.of(context).pop(station),
                            );
                          },
                        ),
                ),
              ],
            ),
          );
        },
      );
    },
  );
}

Widget _highlightMatch(
  String text,
  String query,
  TextStyle? baseStyle,
  TextStyle? highlightStyle,
) {
  if (query.isEmpty) {
    return Text(text, style: baseStyle);
  }
  final lowerText = text.toLowerCase();
  final lowerQuery = query.toLowerCase();
  final start = lowerText.indexOf(lowerQuery);
  if (start < 0) {
    return Text(text, style: baseStyle);
  }
  final end = start + query.length;
  return RichText(
    text: TextSpan(
      style: baseStyle,
      children: [
        TextSpan(text: text.substring(0, start)),
        TextSpan(text: text.substring(start, end), style: highlightStyle),
        TextSpan(text: text.substring(end)),
      ],
    ),
  );
}

class _FilterBar extends StatelessWidget {
  const _FilterBar({required this.selected, required this.onChange});

  final String selected;
  final ValueChanged<String> onChange;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: const Color(0xFFF1F5F2),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Expanded(
              child: GestureDetector(
                onTap: () => onChange('nearest'),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: selected == 'nearest'
                        ? Theme.of(context).colorScheme.surface
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: selected == 'nearest'
                        ? [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.06),
                              blurRadius: 8,
                              offset: const Offset(0, 4),
                            ),
                          ]
                        : [],
                  ),
                  child: Center(
                    child: Text(
                      'Nearest',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: selected == 'nearest'
                            ? AppTheme.primary
                            : AppTheme.mutedOf(context),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: GestureDetector(
                onTap: () => onChange('availability'),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: selected == 'availability'
                        ? Theme.of(context).colorScheme.surface
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: selected == 'availability'
                        ? [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.06),
                              blurRadius: 8,
                              offset: const Offset(0, 4),
                            ),
                          ]
                        : [],
                  ),
                  child: Center(
                    child: Text(
                      'Available',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: selected == 'availability'
                            ? AppTheme.primary
                            : AppTheme.mutedOf(context),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConnectorFilterBar extends StatelessWidget {
  const _ConnectorFilterBar({
    required this.options,
    required this.selected,
    required this.onChange,
  });

  final List<String> options;
  final String selected;
  final ValueChanged<String> onChange;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 52,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        scrollDirection: Axis.horizontal,
        itemCount: options.length,
        separatorBuilder: (context, index) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final option = options[index];
          final active = option == selected;
          return ChoiceChip(
            label: Text(option == 'all' ? 'All plugs' : option.toUpperCase()),
            selected: active,
            onSelected: (_) => onChange(option),
            labelStyle: Theme.of(context).textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: active ? Colors.white : AppTheme.mutedOf(context),
            ),
            selectedColor: AppTheme.primary,
            backgroundColor: const Color(0xFFF1F5F2),
            side: BorderSide.none,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          );
        },
      ),
    );
  }
}

class _MapView extends StatelessWidget {
  const _MapView({
    required this.position,
    required this.stations,
    required this.snapshots,
    required this.selectedStationId,
    required this.onStationTap,
  });

  final Position? position;
  final List<Station> stations;
  final Map<int, StationSnapshot> snapshots;
  final int? selectedStationId;
  final ValueChanged<Station> onStationTap;

  @override
  Widget build(BuildContext context) {
    final center = position != null
        ? LatLng(position!.latitude, position!.longitude)
        : (stations.isNotEmpty
              ? LatLng(stations.first.latitude, stations.first.longitude)
              : LatLng(27.7172, 85.3240));
    final markers = <Marker>[
      if (position != null)
        Marker(
          point: LatLng(position!.latitude, position!.longitude),
          width: 48,
          height: 48,
          child: const Icon(
            Icons.my_location,
            color: AppTheme.primary,
            size: 32,
          ),
        ),
      ...stations.map((station) {
        final packed = snapshots[station.id]?.packed ?? false;
        final isSelected = station.id == selectedStationId;
        return Marker(
          point: LatLng(station.latitude, station.longitude),
          width: 90,
          height: 90,
          child: GestureDetector(
            onTap: () => onStationTap(station),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isSelected)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surface,
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.12),
                          blurRadius: 8,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Text(
                      station.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                const SizedBox(height: 4),
                Container(
                  height: 42,
                  width: 42,
                  decoration: BoxDecoration(
                    color: packed
                        ? const Color(0xFFFDE8E8)
                        : const Color(0xFFE7F7ED),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: packed ? const Color(0xFFD92D20) : AppTheme.accent,
                      width: 2,
                    ),
                  ),
                  child: Icon(
                    Icons.directions_car,
                    color: packed ? const Color(0xFFD92D20) : AppTheme.accent,
                    size: 24,
                  ),
                ),
              ],
            ),
          ),
        );
      }),
    ];

    return FlutterMap(
      options: MapOptions(initialCenter: center, initialZoom: 15),
      children: [
        TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.evsewa.app',
        ),
        MarkerLayer(markers: markers),
      ],
    );
  }
}

class _StationCard extends StatelessWidget {
  const _StationCard({
    required this.station,
    required this.packed,
    required this.paused,
    required this.availablePorts,
    required this.queuedCount,
    required this.nextFreeMinutes,
    this.hideQueueForUser = false,
    this.livePercent,
    this.distanceKm,
    this.hasUserBooking = false,
    this.onView,
    this.onReserve,
  });

  final Station station;
  final bool packed;
  final bool paused;
  final int availablePorts;
  final int queuedCount;
  final double nextFreeMinutes;
  final bool hideQueueForUser;
  final int? livePercent;
  final double? distanceKm;
  final bool hasUserBooking;
  final VoidCallback? onView;
  final VoidCallback? onReserve;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 16,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  station.name,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: paused
                      ? const Color(0xFFFDE8E8)
                      : packed
                      ? const Color(0xFFFDE8E8)
                      : const Color(0xFFE7F7ED),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  paused ? 'Closed' : (packed ? 'Packed' : 'Open'),
                  style: TextStyle(
                    color: paused
                        ? const Color(0xFFB42318)
                        : packed
                        ? const Color(0xFFB42318)
                        : const Color(0xFF027A48),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            station.location,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          ),
          if (station.avgRating != null) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                const Icon(
                  Icons.star_rounded,
                  color: Color(0xFFF4B400),
                  size: 16,
                ),
                const SizedBox(width: 4),
                Text(
                  '${station.avgRating!.toStringAsFixed(1)} (${station.reviewCount} reviews)',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppTheme.mutedOf(context),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              _InfoChip(icon: Icons.power, label: '${station.avgPowerKw} kW'),
              const SizedBox(width: 8),
              _InfoChip(
                icon: Icons.electric_bolt,
                label: '${station.pricePerKwh.toStringAsFixed(2)}/kWh',
              ),
              if (distanceKm != null) ...[
                const SizedBox(width: 8),
                _InfoChip(
                  icon: Icons.near_me,
                  label: '${distanceKm!.toStringAsFixed(1)} km',
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          if (packed && !hideQueueForUser)
            Text(
              livePercent != null
                  ? 'Charging ${livePercent!}% • Remaining ~${nextFreeMinutes.toStringAsFixed(0)} min • Queue $queuedCount'
                  : 'Next slot free in ~${nextFreeMinutes.toStringAsFixed(0)} min • Queue $queuedCount',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
            ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: onView,
                  style: OutlinedButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    minimumSize: const Size.fromHeight(44),
                  ),
                  child: const Text('View Details'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  onPressed: hasUserBooking || paused ? null : onReserve,
                  style: ElevatedButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    minimumSize: const Size.fromHeight(44),
                  ),
                  child: Text(
                    paused ? 'Closed' : (packed ? 'Join Queue' : 'Book'),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: AppTheme.mutedOf(context)),
          const SizedBox(width: 6),
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          ),
        ],
      ),
    );
  }
}

class _HomeHero extends StatelessWidget {
  const _HomeHero({this.vehicle, this.profile});

  final Vehicle? vehicle;
  final UserProfile? profile;

  @override
  Widget build(BuildContext context) {
    final title = vehicle != null
        ? '${vehicle!.type} ${vehicle!.model}'
        : 'Your EV';
    final connectors = vehicle?.connectorTypes ?? 'Add vehicle';
    final profilePhoto = profile?.profilePicture;
    final photoUrl = profilePhoto != null ? '$apiBaseUrl/$profilePhoto' : null;
    final vehiclePhoto = vehicle?.imagePath;
    final vehiclePhotoUrl = vehiclePhoto != null
        ? '$apiBaseUrl/$vehiclePhoto'
        : null;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.06),
            blurRadius: 14,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: vehiclePhotoUrl != null
                ? Image.network(
                    vehiclePhotoUrl,
                    height: 140,
                    width: double.infinity,
                    fit: BoxFit.cover,
                  )
                : Container(
                    height: 140,
                    width: double.infinity,
                    color: Theme.of(
                      context,
                    ).colorScheme.surfaceContainerHighest,
                    child: const Icon(
                      Icons.directions_car_filled,
                      size: 72,
                      color: AppTheme.primary,
                    ),
                  ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: AppTheme.primary.withOpacity(0.12),
                backgroundImage: photoUrl != null
                    ? NetworkImage(photoUrl)
                    : null,
                child: photoUrl == null
                    ? const Icon(Icons.person, color: AppTheme.primary)
                    : null,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Battery Capacity: 77.4 kWh',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          ),
          Text(
            'Charger Type: $connectors',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.trailing});

  final String title;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        trailing,
      ],
    );
  }
}

class _BookingPreview extends StatelessWidget {
  const _BookingPreview({
    required this.booking,
    required this.stations,
    required this.token,
    this.onActiveTap,
  });

  final Reservation? booking;
  final List<Station> stations;
  final String? token;
  final ValueChanged<Station>? onActiveTap;

  @override
  Widget build(BuildContext context) {
    if (booking == null) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.05),
              blurRadius: 12,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Text(
          'No active bookings',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
    }
    final now = DateTime.now();
    final hasActiveBooking =
        booking!.startTime.isBefore(now) && booking!.endTime.isAfter(now);
    final hasUserBooking = booking!.endTime.isAfter(now);
    final queuePosition = booking!.queuePosition;
    final showQueueInfo =
        !hasActiveBooking && queuePosition != null && queuePosition > 1;
    final timingLabel = booking!.startTime.isAfter(now)
        ? 'Starts in ${_formatDuration(booking!.startTime.difference(now))}'
        : booking!.endTime.isAfter(now)
        ? 'Remaining ${_formatDuration(booking!.endTime.difference(now))}'
        : 'Completed';
    Station? station;
    if (booking != null) {
      for (final item in stations) {
        if (item.id == booking!.stationId) {
          station = item;
          break;
        }
      }
    }
    final card = Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 12,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            station?.name ?? 'Unknown Station',
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          if (booking!.portLabel != null && booking!.portLabel!.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              booking!.portLabel!,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            timingLabel,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          ),
          if (booking!.startTime.isAfter(now)) ...[
            const SizedBox(height: 4),
            Text(
              'Starts on ${_formatDateTime(booking!.startTime)}',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
            ),
          ],
          if (showQueueInfo) ...[
            const SizedBox(height: 4),
            Text(
              'Queue Position: $queuePosition',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              _InfoChip(icon: Icons.near_me, label: '1.2 km'),
              const SizedBox(width: 8),
              _InfoChip(icon: Icons.timer, label: '5 mins'),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: station == null
                      ? null
                      : () => _openStationDetail(
                          context,
                          station!,
                          token,
                          hasUserBooking,
                        ),
                  child: const Text('View Details'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  onPressed: station == null
                      ? null
                      : () => _openDirections(context, station!),
                  child: Text(hasActiveBooking ? 'Active' : 'Get Direction'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
    if (hasActiveBooking && station != null && onActiveTap != null) {
      return InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => onActiveTap!(station!),
        child: card,
      );
    }
    return card;
  }
}

class _MapPreview extends StatelessWidget {
  const _MapPreview({
    required this.position,
    required this.stations,
    required this.snapshots,
    required this.onTap,
  });

  final Position? position;
  final List<Station> stations;
  final Map<int, StationSnapshot> snapshots;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final center = position != null
        ? LatLng(position!.latitude, position!.longitude)
        : (stations.isNotEmpty
              ? LatLng(stations.first.latitude, stations.first.longitude)
              : LatLng(27.7172, 85.3240));
    final markers = <Marker>[
      if (position != null)
        Marker(
          point: LatLng(position!.latitude, position!.longitude),
          width: 26,
          height: 26,
          child: const Icon(
            Icons.my_location,
            color: AppTheme.primary,
            size: 18,
          ),
        ),
      ...stations.map((station) {
        final packed = snapshots[station.id]?.packed ?? false;
        return Marker(
          point: LatLng(station.latitude, station.longitude),
          width: 26,
          height: 26,
          child: Icon(
            Icons.location_on,
            color: packed ? const Color(0xFFD92D20) : AppTheme.accent,
            size: 20,
          ),
        );
      }),
    ];

    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: GestureDetector(
        onTap: onTap,
        child: FlutterMap(
          options: MapOptions(
            initialCenter: center,
            initialZoom: 13,
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.none,
            ),
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.evsewa.app',
            ),
            MarkerLayer(markers: markers),
          ],
        ),
      ),
    );
  }
}

Reservation? _nextBooking(List<Reservation> items) {
  if (items.isEmpty) return null;
  final now = DateTime.now();
  final active = items.where((b) => _isActiveBooking(b, now)).toList()
    ..sort((a, b) => a.endTime.compareTo(b.endTime));
  if (active.isNotEmpty) return active.first;
  final upcoming = items.where((b) => _isUpcomingBooking(b, now)).toList()
    ..sort((a, b) => a.startTime.compareTo(b.startTime));
  if (upcoming.isNotEmpty) {
    return upcoming.first;
  }
  return null;
}

List<Widget> _recentSessions(
  BuildContext context,
  List<Reservation> items,
  List<Station> stations,
) {
  final now = DateTime.now();
  final past = items.where((r) => _isPastBooking(r, now)).toList();
  past.sort((a, b) => b.endTime.compareTo(a.endTime));
  return past.take(2).map((reservation) {
    String stationName = 'Unknown Station';
    for (final station in stations) {
      if (station.id == reservation.stationId) {
        stationName = station.name;
        break;
      }
    }
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 12,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            stationName,
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          if (reservation.portLabel != null &&
              reservation.portLabel!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              reservation.portLabel!,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 4),
          Text(
            'Time: ${_formatTime(reservation.startTime)} - ${_formatTime(reservation.endTime)}',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          ),
        ],
      ),
    );
  }).toList();
}

bool _isActiveBooking(Reservation reservation, DateTime now) {
  if (reservation.status == 'completed' || reservation.status == 'cancelled') {
    return false;
  }
  return !reservation.startTime.isAfter(now) &&
      reservation.endTime.isAfter(now);
}

bool _isUpcomingBooking(Reservation reservation, DateTime now) {
  if (reservation.status == 'upcoming' || reservation.status == 'queued') {
    return reservation.startTime.isAfter(now) &&
        reservation.endTime.isAfter(now);
  }
  if (reservation.status == 'completed' || reservation.status == 'cancelled') {
    return false;
  }
  return reservation.startTime.isAfter(now) && reservation.endTime.isAfter(now);
}

bool _isPastBooking(Reservation reservation, DateTime now) {
  if (reservation.status == 'completed' || reservation.status == 'cancelled') {
    return true;
  }
  return reservation.endTime.isBefore(now);
}

String _normalizeConnectorName(String value) {
  final raw = value.trim().toLowerCase();
  if (raw.isEmpty) return raw;
  if (raw == 'type2' || raw == 'type 2' || raw == 'type-2') return 'type2';
  if (raw == 'ccs2' || raw == 'ccs' || raw == 'ccs-2' || raw == 'ccssae') {
    return 'ccs2';
  }
  if (raw == 'gb/t' || raw == 'gbt' || raw == 'gb-t') return 'gb/t';
  return raw;
}

Set<String> _stationConnectorTypes(Station station) {
  final connectors = <String>{};
  for (final port in station.ports) {
    final normalized = _normalizeConnectorName(port.plug);
    if (normalized.isNotEmpty) connectors.add(normalized);
  }
  for (final plug in station.plugs) {
    final normalized = _normalizeConnectorName(plug.plug);
    if (normalized.isNotEmpty) connectors.add(normalized);
  }
  return connectors;
}

bool _blocksNewBooking(Reservation reservation, DateTime now) {
  if (reservation.status == 'completed' || reservation.status == 'cancelled') {
    return false;
  }
  return reservation.endTime.isAfter(now);
}

bool _shouldHideQueueForStation(
  List<Reservation> bookings,
  int stationId,
  DateTime now,
) {
  for (final reservation in bookings) {
    if (reservation.stationId != stationId) continue;
    if (reservation.status == 'completed' ||
        reservation.status == 'cancelled') {
      continue;
    }
    if (!reservation.endTime.isAfter(now)) continue;
    if (_isActiveBooking(reservation, now)) return true;
    if ((reservation.queuePosition ?? 0) == 1) return true;
  }
  return false;
}

String _formatTime(DateTime dt) {
  final hour = dt.hour == 0
      ? 12
      : dt.hour > 12
      ? dt.hour - 12
      : dt.hour;
  final minute = dt.minute.toString().padLeft(2, '0');
  final period = dt.hour >= 12 ? 'PM' : 'AM';
  return '$hour:$minute $period';
}

String _formatDateTime(DateTime dt) {
  final month = dt.month.toString().padLeft(2, '0');
  final day = dt.day.toString().padLeft(2, '0');
  return '$month/$day ${_formatTime(dt)}';
}

String _formatDuration(Duration duration) {
  final totalSeconds = duration.inSeconds;
  if (totalSeconds <= 0) return '0m 0s';
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '${minutes}m ${seconds}s';
}

class _MapSelectionCard extends StatelessWidget {
  const _MapSelectionCard({
    required this.station,
    required this.snapshot,
    required this.livePercent,
    this.hideQueueForUser = false,
    required this.hasUserBooking,
    required this.onView,
    this.onReserve,
  });

  final Station station;
  final StationSnapshot? snapshot;
  final int? livePercent;
  final bool hideQueueForUser;
  final bool hasUserBooking;
  final VoidCallback onView;
  final VoidCallback? onReserve;

  @override
  Widget build(BuildContext context) {
    final packed = snapshot?.packed ?? false;
    final paused = snapshot?.paused ?? false;
    final nextFree = snapshot?.nextSlotFreeInMinutes ?? 0;
    final queuedCount = snapshot?.queuedCount ?? 0;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.12),
            blurRadius: 20,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            station.name,
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            station.location,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          ),
          const SizedBox(height: 10),
          if (paused)
            Text(
              'Temporarily closed${snapshot?.pausedUntil != null ? ' until ${_formatTime(snapshot!.pausedUntil!)}' : ''}',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: const Color(0xFFB42318)),
            )
          else if (packed && livePercent != null && !hideQueueForUser)
            Row(
              children: [
                Text(
                  'Charging: $livePercent%',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppTheme.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: livePercent! / 100,
                      minHeight: 8,
                      backgroundColor: Theme.of(
                        context,
                      ).colorScheme.surfaceContainerHighest,
                      color: AppTheme.accent,
                    ),
                  ),
                ),
              ],
            )
          else if (packed && !hideQueueForUser)
            Text(
              'Packed. Next slot ~${nextFree.toStringAsFixed(0)} min • Queue $queuedCount',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: const Color(0xFFB42318)),
            )
          else if (packed)
            Text(
              'Packed',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: const Color(0xFFB42318)),
            )
          else
            Text(
              'Open for reservations',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: const Color(0xFF027A48)),
            ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: onView,
                  style: OutlinedButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    minimumSize: const Size.fromHeight(44),
                  ),
                  child: const Text('View Details'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  onPressed: hasUserBooking || paused ? null : onReserve,
                  style: ElevatedButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    minimumSize: const Size.fromHeight(44),
                  ),
                  child: Text(
                    paused ? 'Closed' : (packed ? 'Join Queue' : 'Book'),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
