import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../api/profile_api.dart';
import '../api/reservations_api.dart';
import '../config.dart';
import '../models/reservation.dart';
import '../state/notifications.dart';
import '../state/shell_navigation.dart';

class NotificationCoordinator extends StatefulWidget {
  const NotificationCoordinator({super.key, required this.token});

  final String token;

  @override
  State<NotificationCoordinator> createState() =>
      _NotificationCoordinatorState();
}

class _NotificationCoordinatorState extends State<NotificationCoordinator> {
  static const Duration _pollInterval = Duration(seconds: 30);

  WebSocketChannel? _channel;
  StreamSubscription? _subscription;
  Timer? _pollTimer;
  final Map<int, Reservation> _reservationsById = <int, Reservation>{};
  Map<int, String> _stationNames = <int, String>{};
  bool _syncing = false;
  bool _pendingSync = false;
  int _runVersion = 0;
  DateTime _lastSyncAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(covariant NotificationCoordinator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.token != widget.token) {
      _stop();
      _reservationsById.clear();
      _start();
    }
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  Future<void> _start() async {
    final runVersion = ++_runVersion;
    await NotificationService.init();
    await NotificationService.setScope(
      _notificationScopeFromToken(widget.token),
    );
    if (!mounted || runVersion != _runVersion) return;
    NotificationService.registerActionHandler(_handleNotificationAction);
    _stationNames = await fetchStationNames();
    if (!mounted || runVersion != _runVersion) return;
    await _syncReservations(notifyChanges: false, runVersion: runVersion);
    if (!mounted || runVersion != _runVersion) return;
    _connectSocket(runVersion);
    _pollTimer = Timer.periodic(
      _pollInterval,
      (_) => _syncReservations(notifyChanges: true, runVersion: runVersion),
    );
  }

  void _stop() {
    _runVersion++;
    _pollTimer?.cancel();
    _subscription?.cancel();
    _channel?.sink.close();
    _pollTimer = null;
    _subscription = null;
    _channel = null;
    _syncing = false;
    _pendingSync = false;
  }

  String _notificationScopeFromToken(String token) {
    try {
      final parts = token.split('.');
      if (parts.length < 2) return 'session_${token.hashCode.abs()}';
      final normalized = base64Url.normalize(parts[1]);
      final payload =
          jsonDecode(utf8.decode(base64Url.decode(normalized)))
              as Map<String, dynamic>;
      final email = payload['sub']?.toString().trim().toLowerCase();
      if (email != null && email.isNotEmpty) {
        return email;
      }
    } catch (_) {}
    return 'session_${max(token.hashCode, 0)}';
  }

  void _connectSocket(int runVersion) {
    final uri = Uri.parse('$wsBaseUrl/ws/bookings?token=${widget.token}');
    _channel = WebSocketChannel.connect(uri);
    _subscription = _channel!.stream.listen(
      (event) {
        try {
          jsonDecode(event as String);
          _scheduleSyncFromSocket(runVersion);
        } catch (_) {}
      },
      onError: (_) => _scheduleReconnect(runVersion),
      onDone: () => _scheduleReconnect(runVersion),
    );
  }

  void _scheduleReconnect(int runVersion) {
    if (runVersion != _runVersion) return;
    _subscription?.cancel();
    _channel?.sink.close();
    _subscription = null;
    _channel = null;
    Future<void>.delayed(const Duration(seconds: 5), () {
      if (!mounted || _channel != null || runVersion != _runVersion) return;
      _connectSocket(runVersion);
    });
  }

  void _scheduleSyncFromSocket(int runVersion) {
    if (runVersion != _runVersion) return;
    final now = DateTime.now();
    if (now.difference(_lastSyncAt).inMilliseconds < 800) {
      _pendingSync = true;
      return;
    }
    _lastSyncAt = now;
    unawaited(_syncReservations(notifyChanges: true, runVersion: runVersion));
  }

  Future<void> _syncReservations({
    required bool notifyChanges,
    int? runVersion,
  }) async {
    final activeRunVersion = runVersion ?? _runVersion;
    if (activeRunVersion != _runVersion) return;
    if (_syncing) {
      _pendingSync = true;
      return;
    }
    _syncing = true;
    try {
      final reservations = await fetchReservations(widget.token);
      if (!mounted || activeRunVersion != _runVersion) return;
      final nextById = <int, Reservation>{
        for (final reservation in reservations) reservation.id: reservation,
      };

      if (notifyChanges) {
        for (final entry in nextById.entries) {
          final previous = _reservationsById[entry.key];
          final current = entry.value;
          if (previous == null) continue;

          final oldPosition = previous.queuePosition;
          final newPosition = current.queuePosition;
          if (oldPosition != null &&
              newPosition != null &&
              newPosition < oldPosition &&
              current.status != 'completed' &&
              current.status != 'cancelled') {
            await NotificationService.showQueueMovedNotification(
              reservation: current,
              stationName: _stationNames[current.stationId] ?? 'station',
              oldPosition: oldPosition,
              newPosition: newPosition,
            );
          }

          if (previous.status == 'queued' && current.status == 'upcoming') {
            await NotificationService.showBookingReadyNotification(
              reservation: current,
              stationName: _stationNames[current.stationId] ?? 'station',
            );
          }
        }
      }

      await NotificationService.syncBookingNotifications(
        reservations,
        _stationNames,
      );
      if (!mounted || activeRunVersion != _runVersion) return;

      _reservationsById
        ..clear()
        ..addAll(nextById);
    } finally {
      _syncing = false;
      if (_pendingSync) {
        _pendingSync = false;
        unawaited(
          _syncReservations(notifyChanges: true, runVersion: activeRunVersion),
        );
      }
    }
  }

  Future<void> _handleNotificationAction(
    String actionId,
    String? payload,
  ) async {
    Map<String, dynamic>? data;
    if (payload != null && payload.isNotEmpty) {
      try {
        data = jsonDecode(payload) as Map<String, dynamic>;
      } catch (_) {}
    }
    final reservationId = (data?['reservationId'] as num?)?.toInt();
    final stationName = data?['stationName']?.toString() ?? 'your station';
    if (reservationId == null) return;

    if (actionId == NotificationService.actionComing) {
      await NotificationService.markReminderHandled(reservationId);
      ShellNavigation.showBookings();
      await NotificationService.showBookingResponseNotification(
        title: 'Booking confirmed',
        body: 'We will keep your booking ready at $stationName.',
      );
      await _syncReservations(notifyChanges: false);
      return;
    }

    if (actionId == NotificationService.actionCancel) {
      await NotificationService.markReminderHandled(
        reservationId,
        cancelStartNotification: true,
      );
      final result = await cancelReservation(
        token: widget.token,
        reservationId: reservationId,
      );
      ShellNavigation.showBookings();
      await NotificationService.showBookingResponseNotification(
        title: result.ok ? 'Booking cancelled' : 'Unable to cancel booking',
        body: result.ok
            ? 'Your booking at $stationName has been cancelled.'
            : (result.message ?? 'Please open the app and try again.'),
      );
      await _syncReservations(notifyChanges: false);
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
