import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import '../models/reservation.dart';

class StoredNotificationItem {
  const StoredNotificationItem({
    required this.id,
    required this.title,
    required this.body,
    required this.timestampMillis,
  });

  final int id;
  final String title;
  final String body;
  final int timestampMillis;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'body': body,
    'timestampMillis': timestampMillis,
  };

  factory StoredNotificationItem.fromJson(Map<String, dynamic> json) {
    return StoredNotificationItem(
      id: (json['id'] as num?)?.toInt() ?? 0,
      title: json['title']?.toString() ?? '',
      body: json['body']?.toString() ?? '',
      timestampMillis: (json['timestampMillis'] as num?)?.toInt() ?? 0,
    );
  }
}

typedef NotificationActionHandler =
    Future<void> Function(String actionId, String? payload);

class NotificationService {
  static const String bookingReminderChannelId = 'booking_reminder';
  static const String queueUpdatesChannelId = 'queue_updates';
  static const String bookingReminderCategoryId = 'booking_reminder_actions';
  static const String actionComing = 'booking_coming';
  static const String actionCancel = 'booking_cancel';
  static const Duration bookingReminderLeadTime = Duration(minutes: 5);
  static const Duration bookingActionCutoff = Duration(minutes: 2);
  static const Duration bookingStartLeadTime = Duration(seconds: 5);
  static const Duration bookingStartReplayWindow = Duration(seconds: 30);

  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static bool _initialized = false;
  static final Set<int> _scheduledBookingNotificationIds = <int>{};
  static NotificationActionHandler? _actionHandler;
  static String _scope = 'anonymous';

  static Future<void> init() async {
    if (_initialized) return;
    tz.initializeTimeZones();
    try {
      final timezoneInfo = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(timezoneInfo.identifier));
    } catch (_) {
      tz.setLocalLocation(tz.getLocation('UTC'));
    }

    const androidSettings = AndroidInitializationSettings(
      '@mipmap/ic_launcher',
    );
    final darwinSettings = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
      defaultPresentAlert: true,
      defaultPresentBadge: true,
      defaultPresentSound: true,
      notificationCategories: <DarwinNotificationCategory>[
        DarwinNotificationCategory(
          bookingReminderCategoryId,
          actions: <DarwinNotificationAction>[
            DarwinNotificationAction.plain(
              actionComing,
              'Coming',
              options: <DarwinNotificationActionOption>{
                DarwinNotificationActionOption.foreground,
              },
            ),
            DarwinNotificationAction.plain(
              actionCancel,
              'Cancel',
              options: <DarwinNotificationActionOption>{
                DarwinNotificationActionOption.destructive,
                DarwinNotificationActionOption.foreground,
              },
            ),
          ],
        ),
      ],
    );
    final settings = InitializationSettings(
      android: androidSettings,
      iOS: darwinSettings,
      macOS: darwinSettings,
    );
    await _plugin.initialize(
      settings,
      onDidReceiveNotificationResponse: _handleNotificationResponse,
    );
    final androidPlugin = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    await androidPlugin?.requestNotificationsPermission();
    await androidPlugin?.createNotificationChannel(_bookingReminderChannel);
    await androidPlugin?.createNotificationChannel(_queueUpdatesChannel);
    if (!kIsWeb) {
      await androidPlugin?.requestExactAlarmsPermission();
    }
    _initialized = true;
  }

  static void registerActionHandler(NotificationActionHandler handler) {
    _actionHandler = handler;
  }

  static Future<void> setScope(String scope) async {
    await init();
    final normalized = scope.trim().isEmpty
        ? 'anonymous'
        : scope.trim().toLowerCase();
    if (_scope == normalized) return;
    await dismissActiveUserNotifications();
    _scope = normalized;
  }

  static Future<void> dismissActiveUserNotifications() async {
    await init();
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs
        .getKeys()
        .where((key) => key.contains('_${_scope}_'))
        .toList();
    for (final key in keys) {
      final reservationId = _reservationIdFromStateKey(key);
      if (reservationId != null) {
        await _plugin.cancel(_reminderId(reservationId));
        await _plugin.cancel(_startId(reservationId));
        await _plugin.cancel(_queueId(reservationId));
        await _plugin.cancel(_statusId(reservationId));
      }
    }
    _scheduledBookingNotificationIds.clear();
  }

  static Future<void> clearActiveUserNotifications() async {
    await init();
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs
        .getKeys()
        .where((key) => key.contains('_${_scope}_'))
        .toList();
    for (final key in keys) {
      final reservationId = _reservationIdFromStateKey(key);
      if (reservationId != null) {
        await _plugin.cancel(_reminderId(reservationId));
        await _plugin.cancel(_startId(reservationId));
        await _plugin.cancel(_queueId(reservationId));
        await _plugin.cancel(_statusId(reservationId));
      }
      await prefs.remove(key);
    }
    await prefs.remove(_inboxKey);
    _scheduledBookingNotificationIds.clear();
  }

  static Future<void> syncBookingNotifications(
    List<Reservation> reservations,
    Map<int, String> stationNames,
  ) async {
    await init();
    final now = DateTime.now();
    final prefs = await SharedPreferences.getInstance();
    final desiredIds = <int>{};
    final activeReservationIds = <int>{};

    for (final reservation in reservations) {
      if (reservation.status == 'completed' ||
          reservation.status == 'cancelled') {
        await _clearReservationState(reservation.id, prefs: prefs);
        continue;
      }

      activeReservationIds.add(reservation.id);
      final stationName = stationNames[reservation.stationId] ?? 'station';
      final payload = jsonEncode({
        'reservationId': reservation.id,
        'stationId': reservation.stationId,
        'stationName': stationName,
        'startTime': reservation.startTime.toIso8601String(),
        'status': reservation.status,
      });
      final reminderId = _reminderId(reservation.id);
      final startId = _startId(reservation.id);
      final reminderHandled =
          prefs.getBool(_handledKey(reservation.id)) ?? false;
      final reminderMode = prefs.getString(_reminderModeKey(reservation.id));
      final startDelivered =
          prefs.getBool(_startDeliveredKey(reservation.id)) ?? false;
      final reminderWindowStart = reservation.startTime.subtract(
        bookingReminderLeadTime,
      );
      final reminderActionCutoff = reservation.startTime.subtract(
        bookingActionCutoff,
      );

      if (reminderHandled || !reservation.startTime.isAfter(now)) {
        await _plugin.cancel(reminderId);
      } else if (reminderWindowStart.isAfter(now)) {
        desiredIds.add(reminderId);
        await prefs.remove(_reminderModeKey(reservation.id));
        await _plugin.cancel(reminderId);
        await _plugin.zonedSchedule(
          reminderId,
          _reminderTitle(reservation.startTime),
          _reminderBody(stationName, reservation.startTime),
          tz.TZDateTime.from(reminderWindowStart, tz.local),
          NotificationDetails(
            android: _bookingReminderDetails,
            iOS: _bookingReminderDarwinDetails,
            macOS: _bookingReminderDarwinDetails,
          ),
          payload: payload,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          matchDateTimeComponents: null,
        );
      } else if (now.isBefore(reminderActionCutoff)) {
        desiredIds.add(reminderId);
        final needsActionReminder = reminderMode != 'action';
        if (needsActionReminder) {
          await _plugin.show(
            reminderId,
            _reminderTitle(reservation.startTime),
            _reminderBody(stationName, reservation.startTime),
            NotificationDetails(
              android: _bookingReminderDetails,
              iOS: _bookingReminderDarwinDetails,
              macOS: _bookingReminderDarwinDetails,
            ),
            payload: payload,
          );
          await _upsertInboxItem(
            id: reminderId,
            title: _reminderTitle(reservation.startTime),
            body: _reminderBody(stationName, reservation.startTime),
          );
          await prefs.setString(_reminderModeKey(reservation.id), 'action');
        }
      } else if (reservation.startTime.isAfter(now)) {
        desiredIds.add(reminderId);
        final needsInfoReminder = reminderMode != 'info';
        if (needsInfoReminder) {
          await _plugin.show(
            reminderId,
            _reminderTitle(reservation.startTime),
            _reminderInfoBody(stationName, reservation.startTime),
            NotificationDetails(
              android: _bookingReminderInfoDetails,
              iOS: _darwinDetails,
              macOS: _darwinDetails,
            ),
            payload: payload,
          );
          await _upsertInboxItem(
            id: reminderId,
            title: _reminderTitle(reservation.startTime),
            body: _reminderInfoBody(stationName, reservation.startTime),
          );
          await prefs.setString(_reminderModeKey(reservation.id), 'info');
        }
      }

      final startNotifyAt = reservation.startTime.subtract(
        bookingStartLeadTime,
      );
      if (reservation.endTime.isAfter(now) && startDelivered) {
        desiredIds.add(startId);
      }
      if (reservation.endTime.isAfter(now) && startNotifyAt.isAfter(now)) {
        desiredIds.add(startId);
        await _plugin.cancel(startId);
        await _plugin.zonedSchedule(
          startId,
          _startedTitle(reservation.startTime),
          _startedBody(stationName, reservation.startTime),
          tz.TZDateTime.from(startNotifyAt, tz.local),
          NotificationDetails(
            android: _bookingStartedDetails,
            iOS: _darwinDetails,
            macOS: _darwinDetails,
          ),
          payload: payload,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          matchDateTimeComponents: null,
        );
      }

      final shouldShowStartedNow =
          reservation.endTime.isAfter(now) &&
          !startDelivered &&
          !startNotifyAt.isAfter(now) &&
          now.difference(reservation.startTime) <= bookingStartReplayWindow;
      if (shouldShowStartedNow) {
        desiredIds.add(startId);
        await _plugin.cancel(reminderId);
        await clearInboxItem(reminderId);
        await _plugin.show(
          startId,
          _startedTitle(reservation.startTime),
          _startedBody(stationName, reservation.startTime),
          NotificationDetails(
            android: _bookingStartedDetails,
            iOS: _darwinDetails,
            macOS: _darwinDetails,
          ),
          payload: payload,
        );
        await _upsertInboxItem(
          id: startId,
          title: _startedTitle(reservation.startTime),
          body: _startedBody(stationName, reservation.startTime),
        );
        await prefs.setBool(_startDeliveredKey(reservation.id), true);
        await prefs.setBool(_handledKey(reservation.id), true);
      }
    }

    await _cancelStaleBookingNotifications(desiredIds);
    await _clearInactiveReservationState(activeReservationIds, prefs: prefs);
    _scheduledBookingNotificationIds
      ..clear()
      ..addAll(desiredIds);
  }

  static Future<void> markReminderHandled(
    int reservationId, {
    bool cancelStartNotification = false,
  }) async {
    await init();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_handledKey(reservationId), true);
    await _plugin.cancel(_reminderId(reservationId));
    await clearInboxItem(_reminderId(reservationId));
    await prefs.setInt(
      _lastReminderKey(reservationId),
      DateTime.now().millisecondsSinceEpoch,
    );
    if (cancelStartNotification) {
      await _plugin.cancel(_startId(reservationId));
      await clearInboxItem(_startId(reservationId));
      await prefs.remove(_startDeliveredKey(reservationId));
    }
  }

  static Future<void> showQueueMovedNotification({
    required Reservation reservation,
    required String stationName,
    required int oldPosition,
    required int newPosition,
  }) async {
    await init();
    final prefs = await SharedPreferences.getInstance();
    final lastNotifiedPosition = prefs.getInt(
      _queuePositionKey(reservation.id),
    );
    if (lastNotifiedPosition != null && lastNotifiedPosition == newPosition) {
      return;
    }
    final body = newPosition <= 1
        ? 'You are next in line at $stationName.'
        : 'Your queue position moved from #$oldPosition to #$newPosition at $stationName.';
    await _plugin.show(
      _queueId(reservation.id),
      'Queue updated',
      body,
      NotificationDetails(
        android: _queueDetails,
        iOS: _darwinDetails,
        macOS: _darwinDetails,
      ),
    );
    await prefs.setInt(_queuePositionKey(reservation.id), newPosition);
    await _upsertInboxItem(
      id: _queueId(reservation.id),
      title: 'Queue updated',
      body: body,
    );
  }

  static Future<void> showBookingReadyNotification({
    required Reservation reservation,
    required String stationName,
  }) async {
    await init();
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_bookingReadyKey(reservation.id)) ?? false) {
      return;
    }
    final body =
        'Your queued booking is now scheduled at $stationName for ${_formatTime(reservation.startTime)}.';
    await _plugin.show(
      _statusId(reservation.id),
      'Booking ready',
      body,
      NotificationDetails(
        android: _queueDetails,
        iOS: _darwinDetails,
        macOS: _darwinDetails,
      ),
    );
    await prefs.setBool(_bookingReadyKey(reservation.id), true);
    await _upsertInboxItem(
      id: _statusId(reservation.id),
      title: 'Booking ready',
      body: body,
    );
  }

  static Future<void> showBookingResponseNotification({
    required String title,
    required String body,
  }) async {
    await init();
    await _plugin.show(
      999002,
      title,
      body,
      NotificationDetails(
        android: _queueDetails,
        iOS: _darwinDetails,
        macOS: _darwinDetails,
      ),
    );
    await _upsertInboxItem(id: 999002, title: title, body: body);
  }

  static Future<void> showTestNotification() async {
    await init();
    const body =
        'Notifications are working and should appear in the notification bar.';
    await _plugin.show(
      999001,
      'EV Sewa Test',
      body,
      NotificationDetails(
        android: _queueDetails,
        iOS: _darwinDetails,
        macOS: _darwinDetails,
      ),
    );
    await _upsertInboxItem(id: 999001, title: 'EV Sewa Test', body: body);
  }

  static Future<List<StoredNotificationItem>> getInboxItems() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_inboxKey) ?? <String>[];
    return raw
        .map(
          (entry) => StoredNotificationItem.fromJson(
            jsonDecode(entry) as Map<String, dynamic>,
          ),
        )
        .toList()
      ..sort((a, b) => b.timestampMillis.compareTo(a.timestampMillis));
  }

  static Future<void> clearInboxItem(int id) async {
    final prefs = await SharedPreferences.getInstance();
    final items = await getInboxItems();
    final filtered = items.where((item) => item.id != id).toList();
    await prefs.setStringList(
      _inboxKey,
      filtered.map((item) => jsonEncode(item.toJson())).toList(),
    );
    await _plugin.cancel(id);
  }

  static Future<void> clearInbox() async {
    final prefs = await SharedPreferences.getInstance();
    final items = await getInboxItems();
    for (final item in items) {
      await _plugin.cancel(item.id);
    }
    await prefs.remove(_inboxKey);
  }

  static Future<void> _handleNotificationResponse(
    NotificationResponse response,
  ) async {
    final actionId = response.actionId ?? '';
    if (actionId.isEmpty) return;
    await _actionHandler?.call(actionId, response.payload);
  }

  static Future<void> _cancelStaleBookingNotifications(
    Set<int> desiredIds,
  ) async {
    final pending = await _plugin.pendingNotificationRequests();
    for (final request in pending) {
      if (_isManagedBookingNotificationId(request.id) &&
          !desiredIds.contains(request.id)) {
        await _plugin.cancel(request.id);
      }
    }
  }

  static Future<void> _clearInactiveReservationState(
    Set<int> activeReservationIds, {
    required SharedPreferences prefs,
  }) async {
    final keys = prefs.getKeys();
    for (final key in keys) {
      final reservationId = _reservationIdFromStateKey(key);
      if (reservationId != null &&
          !activeReservationIds.contains(reservationId)) {
        await _clearReservationState(reservationId, prefs: prefs);
      }
    }
  }

  static Future<void> _clearReservationState(
    int reservationId, {
    SharedPreferences? prefs,
  }) async {
    final store = prefs ?? await SharedPreferences.getInstance();
    await store.remove(_handledKey(reservationId));
    await store.remove(_lastReminderKey(reservationId));
    await store.remove(_reminderModeKey(reservationId));
    await store.remove(_startDeliveredKey(reservationId));
    await store.remove(_queuePositionKey(reservationId));
    await store.remove(_bookingReadyKey(reservationId));
    await _plugin.cancel(_reminderId(reservationId));
    await _plugin.cancel(_startId(reservationId));
    await _plugin.cancel(_queueId(reservationId));
    await _plugin.cancel(_statusId(reservationId));
    await clearInboxItem(_reminderId(reservationId));
    await clearInboxItem(_startId(reservationId));
    await clearInboxItem(_queueId(reservationId));
    await clearInboxItem(_statusId(reservationId));
  }

  static Future<void> _upsertInboxItem({
    required int id,
    required String title,
    required String body,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final items = await getInboxItems();
    final existingIndex = items.indexWhere((item) => item.id == id);
    final timestamp =
        existingIndex >= 0 &&
            items[existingIndex].title == title &&
            items[existingIndex].body == body
        ? items[existingIndex].timestampMillis
        : DateTime.now().millisecondsSinceEpoch;
    final updated = StoredNotificationItem(
      id: id,
      title: title,
      body: body,
      timestampMillis: timestamp,
    );
    if (existingIndex >= 0) {
      items[existingIndex] = updated;
    } else {
      items.add(updated);
    }
    items.sort((a, b) => b.timestampMillis.compareTo(a.timestampMillis));
    await prefs.setStringList(
      _inboxKey,
      items.take(30).map((item) => jsonEncode(item.toJson())).toList(),
    );
  }

  static bool _isManagedBookingNotificationId(int id) {
    return (id >= 100000 && id < 200000) || (id >= 400000 && id < 500000);
  }

  static int? _reservationIdFromStateKey(String key) {
    for (final prefix in <String>[
      _handledPrefix,
      _lastReminderPrefix,
      _reminderModePrefix,
      _startDeliveredPrefix,
      _queuePositionPrefix,
      _bookingReadyPrefix,
    ]) {
      final scopedPrefix = _scoped(prefix);
      if (key.startsWith(scopedPrefix)) {
        return int.tryParse(key.substring(scopedPrefix.length));
      }
    }
    return null;
  }

  static String _handledKey(int reservationId) =>
      '${_scoped(_handledPrefix)}$reservationId';
  static String _lastReminderKey(int reservationId) =>
      '${_scoped(_lastReminderPrefix)}$reservationId';
  static String _reminderModeKey(int reservationId) =>
      '${_scoped(_reminderModePrefix)}$reservationId';
  static String _startDeliveredKey(int reservationId) =>
      '${_scoped(_startDeliveredPrefix)}$reservationId';
  static String _queuePositionKey(int reservationId) =>
      '${_scoped(_queuePositionPrefix)}$reservationId';
  static String _bookingReadyKey(int reservationId) =>
      '${_scoped(_bookingReadyPrefix)}$reservationId';

  static int _reminderId(int reservationId) => 100000 + reservationId;
  static int _queueId(int reservationId) => 200000 + reservationId;
  static int _statusId(int reservationId) => 300000 + reservationId;
  static int _startId(int reservationId) => 400000 + reservationId;

  static String get _inboxKey => 'notification_inbox_${_scope}';
  static const String _handledPrefix = 'booking_notification_handled';
  static const String _lastReminderPrefix = 'booking_notification_last';
  static const String _reminderModePrefix = 'booking_notification_mode';
  static const String _startDeliveredPrefix = 'booking_notification_started';
  static const String _queuePositionPrefix = 'booking_queue_position';
  static const String _bookingReadyPrefix = 'booking_ready';

  static String _scoped(String key) => '${key}_${_scope}_';

  static const AndroidNotificationChannel _bookingReminderChannel =
      AndroidNotificationChannel(
        bookingReminderChannelId,
        'Booking Reminders',
        description: 'Booking reminders and start-time alerts',
        importance: Importance.max,
        playSound: true,
      );

  static const AndroidNotificationChannel _queueUpdatesChannel =
      AndroidNotificationChannel(
        queueUpdatesChannelId,
        'Queue Updates',
        description: 'Queue progress and booking updates',
        importance: Importance.max,
        playSound: true,
      );

  static AndroidNotificationDetails get _bookingReminderDetails =>
      const AndroidNotificationDetails(
        bookingReminderChannelId,
        'Booking Reminders',
        channelDescription: 'Booking reminders and start-time alerts',
        importance: Importance.max,
        priority: Priority.high,
        visibility: NotificationVisibility.public,
        ticker: 'Charging reminder',
        playSound: true,
        autoCancel: false,
        ongoing: true,
        onlyAlertOnce: false,
        category: AndroidNotificationCategory.reminder,
        actions: <AndroidNotificationAction>[
          AndroidNotificationAction(
            actionComing,
            'Coming',
            showsUserInterface: true,
            cancelNotification: false,
          ),
          AndroidNotificationAction(
            actionCancel,
            'Cancel',
            showsUserInterface: true,
            cancelNotification: false,
          ),
        ],
      );

  static AndroidNotificationDetails get _bookingReminderInfoDetails =>
      const AndroidNotificationDetails(
        bookingReminderChannelId,
        'Booking Reminders',
        channelDescription: 'Booking reminders and start-time alerts',
        importance: Importance.max,
        priority: Priority.high,
        visibility: NotificationVisibility.public,
        ticker: 'Booking reminder',
        playSound: true,
        autoCancel: false,
        ongoing: true,
        onlyAlertOnce: true,
        category: AndroidNotificationCategory.reminder,
      );

  static AndroidNotificationDetails get _bookingStartedDetails =>
      const AndroidNotificationDetails(
        bookingReminderChannelId,
        'Booking Reminders',
        channelDescription: 'Booking reminders and start-time alerts',
        importance: Importance.max,
        priority: Priority.high,
        visibility: NotificationVisibility.public,
        ticker: 'Booking started',
        playSound: true,
        autoCancel: false,
        ongoing: false,
        onlyAlertOnce: true,
        category: AndroidNotificationCategory.status,
      );

  static AndroidNotificationDetails get _queueDetails =>
      const AndroidNotificationDetails(
        queueUpdatesChannelId,
        'Queue Updates',
        channelDescription: 'Queue progress and booking updates',
        importance: Importance.max,
        priority: Priority.high,
        visibility: NotificationVisibility.public,
        ticker: 'Queue update',
        playSound: true,
        category: AndroidNotificationCategory.status,
      );

  static const DarwinNotificationDetails _darwinDetails =
      DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      );

  static const DarwinNotificationDetails _bookingReminderDarwinDetails =
      DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
        categoryIdentifier: bookingReminderCategoryId,
      );
}

String _reminderTitle(DateTime startTime) {
  return 'Booking at ${_formatTime(startTime)}';
}

String _reminderBody(String stationName, DateTime startTime) {
  return 'Your booking at $stationName is at ${_formatTime(startTime)}. Tap Coming or Cancel.';
}

String _startedTitle(DateTime startTime) {
  return 'Charging starts at ${_formatTime(startTime)}';
}

String _reminderInfoBody(String stationName, DateTime startTime) {
  return 'Your booking at $stationName is at ${_formatTime(startTime)}.';
}

String _startedBody(String stationName, DateTime startTime) {
  return 'Your booking at $stationName starts at ${_formatTime(startTime)}. Please arrive now.';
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
