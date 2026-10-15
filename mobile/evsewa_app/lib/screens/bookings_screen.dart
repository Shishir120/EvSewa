import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../config.dart';
import '../api/profile_api.dart';
import '../api/reservations_api.dart';
import '../models/reservation.dart';
import '../state/auth_controller.dart';
import '../state/stations_controller.dart';
import '../state/user_data_controller.dart';
import '../theme.dart';

enum _BookingListType { active, upcoming, past }

class BookingsScreen extends StatefulWidget {
  const BookingsScreen({super.key});

  @override
  State<BookingsScreen> createState() => _BookingsScreenState();
}

class _BookingsScreenState extends State<BookingsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  List<Reservation> _reservations = [];
  bool _loading = true;
  final Set<int> _busyReservationIds = <int>{};
  Timer? _timer;
  WebSocketChannel? _channel;
  StreamSubscription? _subscription;
  final Map<int, int> _livePercents = {};
  DateTime _lastReloadAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastLifecycleTickAt = DateTime.now();
  UserDataController? _userDataController;
  int _userDataVersion = 0;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _load();
    final stationsController = context.read<StationsController>();
    if (stationsController.allStations.isEmpty) {
      stationsController.loadAllStations();
    }
    _connectSocket();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      _handleLifecycleTick();
    });
  }

  Future<void> _load() async {
    final auth = context.read<AuthController>();
    final token = auth.token;
    if (token == null) return;
    final data = await fetchReservations(token);
    if (!mounted) return;
    setState(() {
      _reservations = data;
      _loading = false;
    });
  }

  void _setReservationBusy(int reservationId, bool busy) {
    if (!mounted) return;
    setState(() {
      if (busy) {
        _busyReservationIds.add(reservationId);
      } else {
        _busyReservationIds.remove(reservationId);
      }
    });
  }

  void _applyReservationPayload(Map<String, dynamic>? data) {
    if (!mounted || data == null) return;
    final updated = Reservation.fromJson(data);
    setState(() {
      final index = _reservations.indexWhere((item) => item.id == updated.id);
      if (index >= 0) {
        _reservations[index] = updated;
      } else {
        _reservations.add(updated);
      }
    });
  }

  void _applyBookingSocketPayload(List<dynamic> bookings) {
    if (!mounted) return;
    final now = DateTime.now();
    final nextReservations = <Reservation>[];
    for (final item in bookings) {
      final map = item as Map<String, dynamic>;
      final id = map['reservation_id'] as int?;
      final stationId = map['station_id'] as int?;
      final startRaw = map['start_time']?.toString();
      final endRaw = map['end_time']?.toString();
      if (id == null ||
          stationId == null ||
          startRaw == null ||
          endRaw == null) {
        continue;
      }
      final start = DateTime.tryParse(startRaw);
      final end = DateTime.tryParse(endRaw);
      if (start == null || end == null) continue;
      final local = _reservations
          .where((r) => r.id == id)
          .cast<Reservation?>()
          .firstWhere((r) => r != null, orElse: () => null);
      final rawStatus =
          map['status']?.toString() ?? local?.status ?? 'upcoming';
      final effectiveStatus =
          (!start.isAfter(now) &&
              end.isAfter(now) &&
              rawStatus != 'completed' &&
              rawStatus != 'cancelled')
          ? 'active'
          : rawStatus;
      nextReservations.add(
        Reservation(
          id: id,
          stationId: stationId,
          startTime: start,
          endTime: end,
          status: effectiveStatus,
          currentPercent: local?.currentPercent,
          targetPercent: local?.targetPercent,
          requestedKwh: local?.requestedKwh,
          estimatedPrice: local?.estimatedPrice,
          slotType: local?.slotType,
          portNumber:
              (map['port_number'] as num?)?.toInt() ?? local?.portNumber,
          portLabel: local?.portLabel,
          queuePosition: local?.queuePosition,
          queueAhead: local?.queueAhead,
        ),
      );
    }
    if (nextReservations.isEmpty) return;
    setState(() {
      final byId = {
        for (final reservation in _reservations) reservation.id: reservation,
      };
      for (final reservation in nextReservations) {
        final local = byId[reservation.id];
        byId[reservation.id] = Reservation(
          id: reservation.id,
          stationId: reservation.stationId,
          startTime: reservation.startTime,
          endTime: reservation.endTime,
          status: reservation.status,
          currentPercent: local?.currentPercent ?? reservation.currentPercent,
          targetPercent: local?.targetPercent ?? reservation.targetPercent,
          requestedKwh: local?.requestedKwh ?? reservation.requestedKwh,
          estimatedPrice: local?.estimatedPrice ?? reservation.estimatedPrice,
          slotType: local?.slotType ?? reservation.slotType,
          portNumber: reservation.portNumber ?? local?.portNumber,
          portLabel: local?.portLabel ?? reservation.portLabel,
          queuePosition: local?.queuePosition ?? reservation.queuePosition,
          queueAhead: local?.queueAhead ?? reservation.queueAhead,
        );
      }
      _reservations = byId.values.toList();
    });
  }

  void _handleLifecycleTick() {
    if (!mounted) return;
    final now = DateTime.now();
    final crossedBoundary = _reservations.any(
      (reservation) =>
          _bookingPhaseAt(reservation, _lastLifecycleTickAt) !=
          _bookingPhaseAt(reservation, now),
    );
    _lastLifecycleTickAt = now;
    if (crossedBoundary && now.difference(_lastReloadAt).inSeconds >= 1) {
      _lastReloadAt = now;
      _load();
    }
    setState(() {});
  }

  String _bookingPhaseAt(Reservation reservation, DateTime now) {
    if (_isPast(reservation, now)) return 'past';
    if (_isActive(reservation, now)) return 'active';
    return 'upcoming';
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
    _lastReloadAt = DateTime.now();
    _load();
  }

  @override
  void dispose() {
    _userDataController?.removeListener(_handleUserDataChanged);
    _timer?.cancel();
    _subscription?.cancel();
    _channel?.sink.close();
    _tabController.dispose();
    super.dispose();
  }

  void _connectSocket() {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final uri = Uri.parse('$wsBaseUrl/ws/bookings?token=$token');
    _channel = WebSocketChannel.connect(uri);
    _subscription = _channel!.stream.listen(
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
            final id = map['reservation_id'] as int?;
            final percent = map['percent'] as int?;
            final status = map['status']?.toString();
            final startTime = map['start_time']?.toString();
            final endTime = map['end_time']?.toString();
            if (id != null) {
              serverIds.add(id);
              if (percent != null) {
                _livePercents[id] = percent;
              }
              if (status != null) {
                serverStatusById[id] = status;
              }
              if (startTime != null) {
                serverStartById[id] = DateTime.parse(
                  startTime,
                ).toIso8601String();
              }
              if (endTime != null) {
                serverEndById[id] = DateTime.parse(endTime).toIso8601String();
              }
            }
          }
          _applyBookingSocketPayload(bookings);
          _reloadIfListChanged(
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

  void _reloadIfListChanged(
    Set<int> serverIds,
    Map<int, String> serverStatusById,
    Map<int, String> serverStartById,
    Map<int, String> serverEndById,
  ) {
    if (_loading) return;
    final now = DateTime.now();
    if (now.difference(_lastReloadAt).inSeconds < 2) return;

    final localById = <int, Reservation>{
      for (final reservation in _reservations) reservation.id: reservation,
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
      _lastReloadAt = now;
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final stations = context.watch<StationsController>().allStations;
    final now = DateTime.now();
    final active = _reservations.where((r) => _isActive(r, now)).toList()
      ..sort((a, b) => a.startTime.compareTo(b.startTime));
    final upcoming = _reservations.where((r) => _isUpcoming(r, now)).toList()
      ..sort((a, b) => a.startTime.compareTo(b.startTime));
    final past = _reservations.where((r) => _isPast(r, now)).toList()
      ..sort((a, b) => b.endTime.compareTo(a.endTime));

    return Scaffold(
      appBar: AppBar(
        title: const Text('My Bookings'),
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(text: 'Active'),
            Tab(text: 'Upcoming'),
            Tab(text: 'Past'),
          ],
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : TabBarView(
              controller: _tabController,
              children: [
                _buildList(active, stations, type: _BookingListType.active),
                _buildList(upcoming, stations, type: _BookingListType.upcoming),
                _buildList(past, stations, type: _BookingListType.past),
              ],
            ),
    );
  }

  Widget _buildList(
    List<Reservation> list,
    List stations, {
    required _BookingListType type,
  }) {
    if (list.isEmpty) {
      return const Center(child: Text('No bookings'));
    }
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: list.length,
      separatorBuilder: (_, __) => const SizedBox(height: 14),
      itemBuilder: (context, index) {
        final reservation = list[index];
        final isBusy = _busyReservationIds.contains(reservation.id);
        String stationName = 'Unknown Station';
        for (final station in stations) {
          if (station.id == reservation.stationId) {
            stationName = station.name;
            break;
          }
        }
        final currentPercent = reservation.currentPercent ?? 0;
        final targetPercent = reservation.targetPercent ?? currentPercent;
        final isActive = type == _BookingListType.active;
        final isUpcoming = type == _BookingListType.upcoming;
        final isPast = type == _BookingListType.past;
        final basePercent = reservation.startTime.isAfter(DateTime.now())
            ? currentPercent
            : _estimateBatteryPercent(reservation);
        final livePercent = _livePercents[reservation.id];
        final displayPercent = isPast
            ? targetPercent
            : isUpcoming
            ? currentPercent
            : (livePercent ?? basePercent);
        return GestureDetector(
          onTap: () => _showBookingInfo(context, reservation),
          child: _BookingCard(
            stationName: stationName,
            portLabel: reservation.portLabel,
            percent: displayPercent,
            currentPercent: currentPercent,
            targetPercent: targetPercent,
            start: reservation.startTime,
            end: reservation.endTime,
            slotType: reservation.slotType ?? 'AC',
            price: reservation.estimatedPrice,
            isActive: isActive,
            showProgress: isActive,
            actionsBusy: isBusy,
            queuePosition: reservation.queuePosition,
            queueAhead: reservation.queueAhead,
            onComplete: reservation.isActive && !isBusy
                ? () async {
                    final token = context.read<AuthController>().token;
                    if (token == null) return;
                    _setReservationBusy(reservation.id, true);
                    final result = await completeReservation(
                      token: token,
                      reservationId: reservation.id,
                    );
                    _setReservationBusy(reservation.id, false);
                    if (!result.ok && mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(result.message ?? 'Failed')),
                      );
                      return;
                    }
                    _applyReservationPayload(result.data);
                    await _load();
                  }
                : null,
            onCancel: !isBusy && (isUpcoming || isActive)
                ? () async {
                    final proceed = await _confirmCancel(context);
                    if (proceed != true) return;
                    final token = context.read<AuthController>().token;
                    if (token == null) return;
                    _setReservationBusy(reservation.id, true);
                    final result = await cancelReservation(
                      token: token,
                      reservationId: reservation.id,
                    );
                    _setReservationBusy(reservation.id, false);
                    if (!result.ok && mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(result.message ?? 'Failed')),
                      );
                      return;
                    }
                    if (!mounted) return;
                    setState(() {
                      _reservations.removeWhere(
                        (item) => item.id == reservation.id,
                      );
                      _busyReservationIds.remove(reservation.id);
                      _livePercents.remove(reservation.id);
                    });
                    await _load();
                  }
                : null,
          ),
        );
      },
    );
  }

  Future<bool?> _confirmCancel(BuildContext context) {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cancel Booking'),
        content: const Text('Do you want to cancel this booking?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('No'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Yes, Cancel'),
          ),
        ],
      ),
    );
  }

  int _estimateBatteryPercent(Reservation reservation) {
    final current = reservation.currentPercent ?? 0;
    final target = reservation.targetPercent ?? current;
    if (reservation.endTime.isBefore(DateTime.now())) return target;
    if (reservation.startTime.isAfter(DateTime.now())) return current;
    final elapsed = DateTime.now().difference(reservation.startTime).inSeconds;
    final delta = target - current;
    if (delta <= 0) return current;
    final percent = current + (elapsed ~/ 5);
    return percent > target ? target : percent;
  }

  bool _isActive(Reservation reservation, DateTime now) {
    if (reservation.status == 'completed' ||
        reservation.status == 'cancelled') {
      return false;
    }
    return !reservation.startTime.isAfter(now) &&
        reservation.endTime.isAfter(now);
  }

  bool _isUpcoming(Reservation reservation, DateTime now) {
    if (reservation.status == 'upcoming' || reservation.status == 'queued') {
      return reservation.startTime.isAfter(now) &&
          reservation.endTime.isAfter(now);
    }
    if (reservation.status == 'completed' ||
        reservation.status == 'cancelled') {
      return false;
    }
    return reservation.startTime.isAfter(now) &&
        reservation.endTime.isAfter(now);
  }

  bool _isPast(Reservation reservation, DateTime now) {
    if (reservation.status == 'completed' ||
        reservation.status == 'cancelled') {
      return true;
    }
    return reservation.endTime.isBefore(now);
  }

  void _showBookingInfo(BuildContext context, Reservation reservation) {
    final now = DateTime.now();
    String message;
    if (reservation.startTime.isAfter(now)) {
      final diff = reservation.startTime.difference(now);
      message = 'Starts in ${_formatDuration(diff)}';
    } else if (reservation.endTime.isAfter(now)) {
      final diff = reservation.endTime.difference(now);
      message = 'Remaining ${_formatDuration(diff)}';
    } else {
      message = 'Completed';
    }
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Booking Status'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds % 60;
    return '${minutes}m ${seconds}s';
  }
}

class _BookingCard extends StatelessWidget {
  const _BookingCard({
    required this.stationName,
    this.portLabel,
    required this.percent,
    required this.currentPercent,
    required this.targetPercent,
    required this.start,
    required this.end,
    required this.slotType,
    required this.price,
    required this.isActive,
    required this.showProgress,
    this.actionsBusy = false,
    this.queuePosition,
    this.queueAhead,
    this.onComplete,
    this.onCancel,
  });

  final String stationName;
  final String? portLabel;
  final int percent;
  final int currentPercent;
  final int targetPercent;
  final DateTime start;
  final DateTime end;
  final String slotType;
  final double? price;
  final bool isActive;
  final bool showProgress;
  final bool actionsBusy;
  final int? queuePosition;
  final int? queueAhead;
  final VoidCallback? onComplete;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final showQueueInfo =
        !isActive && queuePosition != null && (queuePosition ?? 0) > 1;
    return Container(
      padding: const EdgeInsets.all(16),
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  stationName,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                child: Text(
                  '$percent%',
                  key: ValueKey<int>(percent),
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: AppTheme.accent,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            portLabel == null || portLabel!.isEmpty
                ? 'Charger: $slotType'
                : 'Charger: $slotType - $portLabel',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Time: ${_formatTime(start)} - ${_formatTime(end)}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppTheme.mutedOf(context),
                  ),
                ),
              ),
              if (price != null)
                Text(
                  'Rs ${price!.toStringAsFixed(2)}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppTheme.mutedOf(context),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          _buildCountdown(context),
          const SizedBox(height: 10),
          if (showProgress) ...[
            TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0, end: percent / 100),
              duration: const Duration(milliseconds: 600),
              curve: Curves.easeOutCubic,
              builder: (context, value, _) => ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: value,
                  minHeight: 8,
                  backgroundColor: Theme.of(
                    context,
                  ).colorScheme.surfaceContainerHighest,
                  color: AppTheme.accent,
                ),
              ),
            ),
            const SizedBox(height: 6),
          ],
          Text(
            '$currentPercent% -> $targetPercent%',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          ),
          if (showQueueInfo) ...[
            const SizedBox(height: 6),
            Text(
              'Queue position: $queuePosition (${queueAhead ?? 0} ahead)',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (onCancel != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: onCancel,
                    child: Text(actionsBusy ? 'Please wait...' : 'Cancel'),
                  ),
                ),
              ],
            ),
          ],
          if (isActive) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: onComplete,
                child: Text(
                  actionsBusy ? 'Please wait...' : 'Complete Charging',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCountdown(BuildContext context) {
    final now = DateTime.now();
    String label;
    if ((queuePosition ?? 0) > 1 && start.isAfter(now)) {
      label =
          'Position $queuePosition in queue • Starts in ${_formatDuration(start.difference(now))}';
    } else if (start.isAfter(now)) {
      label = 'Starts in ${_formatDuration(start.difference(now))}';
    } else if (end.isAfter(now)) {
      label = 'Remaining ${_formatDuration(end.difference(now))}';
    } else {
      label = 'Completed';
    }
    return Text(
      label,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: AppTheme.accent,
        fontWeight: FontWeight.w600,
      ),
    );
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

  String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds % 60;
    return '${minutes}m ${seconds}s';
  }
}
