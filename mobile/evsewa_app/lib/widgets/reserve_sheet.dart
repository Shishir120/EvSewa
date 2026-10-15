import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../state/stations_controller.dart';

import '../api/reservations_api.dart';
import '../config.dart';
import '../models/station.dart';

enum _PortBookingState { available, busy, queued }

class ReserveSheet extends StatefulWidget {
  const ReserveSheet({
    super.key,
    required this.station,
    required this.token,
    this.stationPacked = false,
    this.livePorts = const [],
  });

  final Station station;
  final String token;
  final bool stationPacked;
  final List<StationPort> livePorts;

  @override
  State<ReserveSheet> createState() => _ReserveSheetState();
}

class _StationReservationInterval {
  _StationReservationInterval({
    required this.start,
    required this.end,
    required this.portNumber,
    required this.status,
  });

  final DateTime start;
  final DateTime end;
  final int portNumber;
  final String status;
}

class _PortViewModel {
  _PortViewModel({
    required this.port,
    required this.state,
    required this.queueCount,
    this.nextFreeAt,
  });

  final StationPort port;
  final _PortBookingState state;
  final int queueCount;
  final DateTime? nextFreeAt;
}

class _ReserveSheetState extends State<ReserveSheet> {
  final _batteryController = TextEditingController(text: '50');
  int _currentPercent = 30;
  int _targetPercent = 80;
  DateTime? _selectedStart;
  DateTime? _selectedAvailableUntil;
  int? _selectedMaxTargetPercent;
  bool _submitting = false;
  bool _queueMode = false;
  bool _scheduleLoading = true;
  int? _selectedPortNumber;
  String? _inlineMessage;
  List<_StationReservationInterval> _schedule = [];
  Map<int, _PortViewModel> _portStates = {};
  List<StationPort> _livePorts = [];
  StationsController? _stationsController;

  List<StationPort> get _stationPorts => _livePorts.isNotEmpty
      ? _livePorts
      : (widget.livePorts.isNotEmpty
            ? widget.livePorts
            : (widget.station.ports.isNotEmpty
                  ? widget.station.ports
                  : widget.station.plugs));

  _PortViewModel? get _selectedPortState {
    final portNumber = _selectedPortNumber;
    if (portNumber == null) return null;
    return _portStates[portNumber];
  }

  bool get _selectedPortBusy =>
      _selectedPortState?.state == _PortBookingState.busy;

  bool get _selectedPortPaused => _selectedPortState?.port.paused ?? false;

  _PortViewModel _resolvePortState(
    StationPort port, {
    _PortBookingState? fallbackState,
    int fallbackQueueCount = 0,
    DateTime? fallbackNextFreeAt,
  }) {
    final isBusy =
        !port.paused &&
        (!port.available ||
            port.packed ||
            port.activeUntil != null ||
            port.activeReservationId != null);
    return _PortViewModel(
      port: port,
      state: isBusy
          ? _PortBookingState.busy
          : (fallbackState ?? _PortBookingState.available),
      queueCount: fallbackQueueCount,
      nextFreeAt: port.activeUntil ?? fallbackNextFreeAt,
    );
  }

  int _firstSelectablePortNumber() {
    for (final port in _stationPorts) {
      final blocked = port.paused;
      if (!blocked) return port.portNumber;
    }
    for (final port in _stationPorts) {
      if (!port.paused) return port.portNumber;
    }
    return _stationPorts.isNotEmpty ? _stationPorts.first.portNumber : 1;
  }

  @override
  void initState() {
    super.initState();
    _livePorts = List<StationPort>.from(widget.livePorts);
    _selectedPortNumber = _firstSelectablePortNumber();
    _queueMode = false;
    _loadLiveSnapshot();
    _loadStationSchedule();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = context.read<StationsController>();
    if (_stationsController == controller) return;
    _stationsController?.removeListener(_handleStationSnapshotChanged);
    _stationsController = controller;
    controller.addListener(_handleStationSnapshotChanged);
    _handleStationSnapshotChanged();
  }

  @override
  void dispose() {
    _stationsController?.removeListener(_handleStationSnapshotChanged);
    _batteryController.dispose();
    super.dispose();
  }

  void _handleStationSnapshotChanged() {
    final controller = _stationsController;
    if (controller == null || !mounted) return;
    final snapshot = controller.snapshots[widget.station.id];
    if (snapshot == null || snapshot.ports.isEmpty) return;
    final nextPorts = List<StationPort>.from(snapshot.ports);
    setState(() {
      _livePorts = nextPorts;
      _portStates = {
        for (final port in nextPorts)
          port.portNumber: _resolvePortState(
            port,
            fallbackState: _portStates[port.portNumber]?.state,
            fallbackQueueCount: _portStates[port.portNumber]?.queueCount ?? 0,
            fallbackNextFreeAt: _portStates[port.portNumber]?.nextFreeAt,
          ),
      };
      if (((_selectedPortState?.port.paused ?? false)) &&
          _stationPorts.any((port) {
            final state = _portStates[port.portNumber];
            return !port.paused && state?.state != _PortBookingState.busy;
          })) {
        _selectedPortNumber = _firstSelectablePortNumber();
      }
    });
  }

  Future<void> _loadLiveSnapshot() async {
    try {
      final response = await http
          .get(Uri.parse('$apiBaseUrl/stations/${widget.station.id}/snapshot'))
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return;
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final ports = (data['ports'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => StationPort.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      if (!mounted || ports.isEmpty) return;
      setState(() {
        _livePorts = ports;
        _portStates = {
          for (final port in ports)
            port.portNumber: _resolvePortState(
              port,
              fallbackState: _portStates[port.portNumber]?.state,
              fallbackQueueCount: _portStates[port.portNumber]?.queueCount ?? 0,
              fallbackNextFreeAt: _portStates[port.portNumber]?.nextFreeAt,
            ),
        };
        if (((_selectedPortState?.port.paused ?? false)) &&
            _stationPorts.any((port) {
              final state = _portStates[port.portNumber];
              return !port.paused && state?.state != _PortBookingState.busy;
            })) {
          _selectedPortNumber = _firstSelectablePortNumber();
        }
      });
    } catch (_) {}
  }

  String? get _timeLabel {
    final start = _selectedStart;
    if (start == null) return null;
    final time = TimeOfDay.fromDateTime(start);
    return _formatTimeOfDay(time);
  }

  Future<void> _loadStationSchedule() async {
    try {
      final response = await http
          .get(Uri.parse('$apiBaseUrl/stations/${widget.station.id}/queue'))
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        _applySchedule(const []);
        return;
      }
      final data = jsonDecode(response.body) as List<dynamic>;
      final items = <_StationReservationInterval>[];
      final summaries = <int, _PortViewModel>{
        for (final port in _stationPorts)
          port.portNumber: _resolvePortState(
            port,
            fallbackState: _PortBookingState.available,
            fallbackQueueCount: 0,
          ),
      };
      final now = DateTime.now();
      for (final raw in data) {
        if (raw is! Map<String, dynamic>) continue;
        final startRaw = raw['start_time']?.toString();
        final endRaw = raw['end_time']?.toString();
        final portNumber = (raw['port_number'] as num?)?.toInt() ?? 1;
        final status = (raw['status'] ?? 'upcoming').toString().toLowerCase();
        if (startRaw == null || endRaw == null) continue;
        final start = DateTime.tryParse(startRaw);
        final end = DateTime.tryParse(endRaw);
        if (start == null || end == null) continue;
        items.add(
          _StationReservationInterval(
            start: start,
            end: end,
            portNumber: portNumber,
            status: status,
          ),
        );
        final current = summaries[portNumber];
        if (current == null) continue;
        final activeNow = !start.isAfter(now) && end.isAfter(now);
        final queueCount = current.queueCount + (activeNow ? 0 : 1);
        final nextFreeAt = activeNow
            ? (current.nextFreeAt == null
                  ? end
                  : (end.isBefore(current.nextFreeAt!)
                        ? end
                        : current.nextFreeAt))
            : (current.nextFreeAt == null
                  ? start
                  : (start.isBefore(current.nextFreeAt!)
                        ? start
                        : current.nextFreeAt));
        summaries[portNumber] = _PortViewModel(
          port: current.port,
          state: activeNow ? _PortBookingState.busy : current.state,
          queueCount: queueCount,
          nextFreeAt: nextFreeAt,
        );
      }
      items.sort((a, b) => a.start.compareTo(b.start));
      final mergedSummaries = <int, _PortViewModel>{
        for (final port in _stationPorts)
          port.portNumber: _resolvePortState(
            port,
            fallbackState: summaries[port.portNumber]?.state,
            fallbackQueueCount: summaries[port.portNumber]?.queueCount ?? 0,
            fallbackNextFreeAt: summaries[port.portNumber]?.nextFreeAt,
          ),
      };
      _applySchedule(items, summaries: mergedSummaries);
    } catch (_) {
      _applySchedule(const []);
    }
  }

  void _applySchedule(
    List<_StationReservationInterval> items, {
    Map<int, _PortViewModel>? summaries,
  }) {
    if (!mounted) return;
    final fallbackSummaries = {
      for (final port in _stationPorts)
        port.portNumber: _resolvePortState(
          port,
          fallbackState: _PortBookingState.available,
          fallbackQueueCount: 0,
        ),
    };
    setState(() {
      _scheduleLoading = false;
      _schedule = items;
      _portStates = summaries ?? fallbackSummaries;
      _selectedPortNumber ??= _firstSelectablePortNumber();
      final selectedPort = _selectedPortState?.port;
      if (selectedPort != null &&
          (selectedPort.paused) &&
          _stationPorts.any((port) {
            final state = _portStates[port.portNumber];
            return !port.paused && state?.state != _PortBookingState.busy;
          })) {
        _selectedPortNumber = _firstSelectablePortNumber();
      }
      final selected = _selectedPortState;
      if (selected?.state == _PortBookingState.busy) {
        _queueMode = true;
      } else if (_queueMode) {
        _queueMode = false;
      }
    });
    _recomputeSelectedSlotLimits();
  }

  Iterable<_StationReservationInterval> get _selectedPortSchedule sync* {
    final portNumber = _selectedPortNumber;
    if (portNumber == null) return;
    for (final item in _schedule) {
      if (item.portNumber == portNumber) {
        yield item;
      }
    }
  }

  bool _isBlockedAt(DateTime ts) {
    for (final item in _selectedPortSchedule) {
      if (!item.start.isAfter(ts) && item.end.isAfter(ts)) return true;
    }
    return false;
  }

  DateTime _dayEnd(DateTime day) {
    return DateTime(day.year, day.month, day.day, 23, 59, 59, 999);
  }

  DateTime _nextReservationStartAfter(DateTime ts) {
    DateTime? next;
    for (final item in _selectedPortSchedule) {
      if (item.start.isAfter(ts)) {
        if (next == null || item.start.isBefore(next)) next = item.start;
      }
    }
    return next ?? _dayEnd(ts);
  }

  int? _maxTargetPercentForSlot(DateTime start) {
    if (_scheduleLoading) return null;
    if (_isBlockedAt(start)) return null;

    final availableUntil = _nextReservationStartAfter(start);
    final availableSeconds = availableUntil.difference(start).inSeconds;
    const overheadSeconds = 120;
    final maxDelta = (availableSeconds - overheadSeconds) ~/ 5;
    if (maxDelta < 1) return null;
    final maxDeltaCapped = maxDelta.clamp(1, 100 - _currentPercent);
    final maxTarget = (_currentPercent + maxDeltaCapped).clamp(1, 100);
    if (maxTarget <= _currentPercent) return null;
    return maxTarget;
  }

  void _recomputeSelectedSlotLimits() {
    final start = _selectedStart;
    if (start == null) return;

    if (_scheduleLoading) {
      setState(() {
        _selectedAvailableUntil = null;
        _selectedMaxTargetPercent = null;
      });
      return;
    }

    final maxTarget = _maxTargetPercentForSlot(start);
    final availableUntil = maxTarget == null
        ? null
        : _nextReservationStartAfter(start);
    setState(() {
      _selectedAvailableUntil = availableUntil;
      _selectedMaxTargetPercent = maxTarget;
      if (maxTarget != null && _targetPercent > maxTarget) {
        _targetPercent = maxTarget;
      }
      if (_targetPercent <= _currentPercent) {
        _targetPercent = (_currentPercent + 1).clamp(1, 100);
        if (maxTarget != null && _targetPercent > maxTarget) {
          _targetPercent = maxTarget;
        }
      }
    });
  }

  Future<void> _pickTime() async {
    final picked = await showModalBottomSheet<TimeOfDay>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SafeArea(
        child: StreamBuilder<DateTime>(
          stream: Stream<DateTime>.periodic(
            const Duration(seconds: 1),
            (_) => DateTime.now(),
          ),
          initialData: DateTime.now(),
          builder: (context, snapshot) {
            final now = snapshot.data ?? DateTime.now();
            final options = _buildFutureSlots(now).where((slot) {
              if (!slot.isAfter(now)) return false;
              if (_scheduleLoading) return true;
              return _maxTargetPercentForSlot(slot) != null;
            }).toList();
            if (options.isEmpty) {
              return const Padding(
                padding: EdgeInsets.all(16),
                child: Text('No more time slots available on this port today'),
              );
            }
            return ListView.separated(
              padding: const EdgeInsets.all(12),
              itemCount: options.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final slot = options[index];
                final time = TimeOfDay(hour: slot.hour, minute: slot.minute);
                final label = _formatTimeOfDay(time);
                final maxTarget = _scheduleLoading
                    ? null
                    : _maxTargetPercentForSlot(slot);
                final nextBooking = _scheduleLoading
                    ? null
                    : _nextReservationStartAfter(slot);
                final subtitle = (maxTarget != null && nextBooking != null)
                    ? 'Available until ${_formatTimeOfDay(TimeOfDay.fromDateTime(nextBooking))} - max $maxTarget%'
                    : (_scheduleLoading ? 'Checking availability...' : null);
                return ListTile(
                  title: Text(label),
                  subtitle: subtitle == null ? null : Text(subtitle),
                  onTap: () => Navigator.of(context).pop(time),
                );
              },
            );
          },
        ),
      ),
    );
    if (picked != null) {
      final now = DateTime.now();
      setState(() {
        _selectedStart = DateTime(
          now.year,
          now.month,
          now.day,
          picked.hour,
          picked.minute,
        );
        _inlineMessage = null;
      });
      _recomputeSelectedSlotLimits();
    }
  }

  String _formatTimeOfDay(TimeOfDay time) {
    final hour = time.hourOfPeriod == 0 ? 12 : time.hourOfPeriod;
    final minute = time.minute.toString().padLeft(2, '0');
    final period = time.period == DayPeriod.am ? 'AM' : 'PM';
    return '$hour:$minute $period';
  }

  String _formatDateTime(DateTime dateTime) {
    return _formatTimeOfDay(TimeOfDay.fromDateTime(dateTime));
  }

  List<DateTime> _buildFutureSlots(DateTime now) {
    final start = _nextFiveMinuteSlot(now);
    final options = <DateTime>[];
    for (int i = 0; i < 288; i++) {
      final slot = start.add(Duration(minutes: i * 5));
      if (slot.day != now.day) break;
      options.add(slot);
    }
    return options;
  }

  DateTime _nextFiveMinuteSlot(DateTime now) {
    var slot = DateTime(now.year, now.month, now.day, now.hour, now.minute);
    final minuteBucket = ((slot.minute + 4) ~/ 5) * 5;
    slot = DateTime(slot.year, slot.month, slot.day, slot.hour, minuteBucket);
    if (!slot.isAfter(now)) {
      slot = slot.add(const Duration(minutes: 5));
    }
    return slot;
  }

  Future<void> _submit() async {
    if (_selectedPortPaused) {
      _showError(
        'This port is temporarily paused. Please choose another port.',
      );
      return;
    }
    if (!_queueMode) {
      if (_selectedStart == null) {
        _showError('Select a start time');
        return;
      }
      final now = DateTime.now();
      if (!_selectedStart!.isAfter(now)) {
        _showError('Please choose a future time today.');
        return;
      }
      final maxTarget = _selectedMaxTargetPercent;
      if (maxTarget != null && _targetPercent > maxTarget) {
        final until = _selectedAvailableUntil;
        final untilText = until == null
            ? ''
            : ' before ${_formatDateTime(until)}';
        _showError('Only up to $maxTarget% is possible$untilText.');
        return;
      }
    }
    if (_targetPercent <= _currentPercent) {
      _showError('Target must be above current');
      return;
    }
    final portNumber = _selectedPortNumber;
    if (portNumber == null) {
      _showError('Select a charging port');
      return;
    }

    final battery = double.tryParse(_batteryController.text.trim()) ?? 50;
    setState(() {
      _submitting = true;
    });
    final result = _queueMode
        ? await joinQueueReservation(
            token: widget.token,
            stationId: widget.station.id,
            portNumber: portNumber,
            currentPercent: _currentPercent,
            targetPercent: _targetPercent,
            batteryCapacityKwh: battery,
          )
        : await createQuickReservation(
            token: widget.token,
            stationId: widget.station.id,
            portNumber: portNumber,
            startTimeAmPm: _timeLabel!,
            currentPercent: _currentPercent,
            targetPercent: _targetPercent,
            batteryCapacityKwh: battery,
          );
    if (!mounted) return;
    setState(() {
      _submitting = false;
    });
    if (!result.ok) {
      _showError(result.message ?? 'Reservation failed');
      return;
    }
    final queuedByServer =
        !_queueMode &&
        (result.data?['status']?.toString().toLowerCase() == 'queued');
    if (queuedByServer) {
      _showError('Selected slot is busy. Added to the selected port queue.');
    }
    Navigator.of(context).pop(true);
  }

  void _showError(String message) {
    if (!mounted) return;
    setState(() {
      _inlineMessage = message;
    });
  }

  String _pausedPortLabel(StationPort port) {
    return 'Unavailable';
  }

  String _pausedUntilLabel(StationPort port) {
    if (port.pausedUntil == null) return 'Paused until further notice';
    return 'Paused until ${_formatDateTime(port.pausedUntil!)}';
  }

  String _pausedPortMessage(StationPort port) {
    final reason = (port.pauseReason ?? '').trim();
    if (reason.isNotEmpty) return reason;
    return '${port.label} is under maintenance until ${port.pausedUntil != null ? _formatDateTime(port.pausedUntil!) : 'further notice'}.';
  }

  String _busyPortMessage(_PortViewModel portState) {
    final until = portState.nextFreeAt;
    if (until != null) {
      return '${portState.port.label} is currently busy until ${_formatDateTime(until)}.';
    }
    return '${portState.port.label} is currently busy.';
  }

  String? _portStatusNotice() {
    final selected = _selectedPortState;
    if (selected != null) {
      if (selected.port.paused) return _pausedPortMessage(selected.port);
      if (selected.state == _PortBookingState.busy) {
        return _busyPortMessage(selected);
      }
      if (selected.queueCount > 0 && selected.nextFreeAt != null) {
        return 'There is already ${selected.queueCount} booking${selected.queueCount == 1 ? '' : 's'} ahead on ${selected.port.label}. Select a time to see how much charge fits before ${_formatDateTime(selected.nextFreeAt!)}.';
      }
    }

    final pausedPorts = _stationPorts.where((port) => port.paused).toList();
    if (pausedPorts.isEmpty) return null;
    if (pausedPorts.length == 1) {
      final port = pausedPorts.first;
      return '${port.label} is temporarily paused and unavailable for booking.';
    }
    return '${pausedPorts.length} ports are temporarily paused and unavailable for booking.';
  }

  String _portStateLabel(_PortViewModel portState) {
    switch (portState.state) {
      case _PortBookingState.available:
        if (portState.queueCount > 0) {
          return '${portState.queueCount} booking${portState.queueCount == 1 ? '' : 's'} ahead';
        }
        return 'Available now';
      case _PortBookingState.busy:
        final until = portState.nextFreeAt;
        return until == null
            ? 'Busy now'
            : 'Busy until ${_formatDateTime(until)}';
      case _PortBookingState.queued:
        if (portState.queueCount > 0) {
          return '${portState.queueCount} booking${portState.queueCount == 1 ? '' : 's'} lined up';
        }
        return 'Queued';
    }
  }

  Color _portStateColor(_PortViewModel portState) {
    switch (portState.state) {
      case _PortBookingState.available:
        return const Color(0xFF027A48);
      case _PortBookingState.busy:
        return const Color(0xFFB42318);
      case _PortBookingState.queued:
        return const Color(0xFFB54708);
    }
  }

  @override
  Widget build(BuildContext context) {
    final minTarget = (_currentPercent + 1).clamp(1, 100);
    final maxTarget = _queueMode
        ? 100
        : (_selectedMaxTargetPercent ?? 100).clamp(1, 100);
    final effectiveMaxTarget = maxTarget < minTarget ? minTarget : maxTarget;
    final isTimeLimited =
        !_queueMode && _selectedMaxTargetPercent != null && maxTarget < 100;
    final selectedState = _selectedPortState;
    final showQueueToggle = _selectedPortBusy;
    final statusNotice = _portStatusNotice();
    final mediaQuery = MediaQuery.of(context);

    return AnimatedPadding(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      padding: EdgeInsets.only(bottom: mediaQuery.viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: mediaQuery.size.height * 0.9,
          child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
            children: [
              Text(
                'Reserve ${widget.station.name}',
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                'Choose a charging port first. You can book a free port directly or join the queue for a busy one.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (statusNotice != null) ...[
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF4E5),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFFDB022)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 2),
                        child: Icon(
                          Icons.pause_circle_outline,
                          size: 18,
                          color: Color(0xFFB54708),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          statusNotice,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: const Color(0xFF93370D),
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_inlineMessage != null) ...[
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEE4E2),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFFDA29B)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 2),
                        child: Icon(
                          Icons.info_outline,
                          size: 18,
                          color: Color(0xFFB42318),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _inlineMessage!,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: const Color(0xFF912018),
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Text(
                'Charging Ports',
                style: Theme.of(
                  context,
                ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: _stationPorts.map((port) {
                  final state =
                      _portStates[port.portNumber] ??
                      _PortViewModel(
                        port: port,
                        state: _PortBookingState.available,
                        queueCount: 0,
                      );
                  final selected = _selectedPortNumber == port.portNumber;
                  final accent = _portStateColor(state);
                  final portCard = Container(
                    width: 150,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: port.paused
                          ? const Color(0xFFFEE4E2)
                          : selected
                          ? accent.withOpacity(0.10)
                          : Theme.of(context).colorScheme.surface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: port.paused
                            ? const Color(0xFFFDA29B)
                            : selected
                            ? accent
                            : Theme.of(
                                context,
                              ).colorScheme.surfaceContainerHighest,
                        width: selected && !port.paused ? 1.6 : 1,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              port.paused
                                  ? Icons.pause_circle_filled
                                  : Icons.electric_bolt,
                              size: 16,
                              color: port.paused
                                  ? const Color(0xFFB42318)
                                  : accent,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                port.label,
                                style: Theme.of(context).textTheme.titleSmall
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${port.plug.toUpperCase()} - ${port.power}',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: port.paused
                                    ? const Color(0xFF912018)
                                    : null,
                              ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          port.paused
                              ? _pausedPortLabel(port)
                              : _portStateLabel(state),
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: port.paused
                                    ? const Color(0xFFB42318)
                                    : accent,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                        if (port.paused) ...[
                          const SizedBox(height: 4),
                          Text(
                            _pausedUntilLabel(port),
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: const Color(0xFF912018),
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _pausedPortMessage(port),
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: const Color(0xFF912018)),
                          ),
                        ],
                      ],
                    ),
                  );
                  if (port.paused) {
                    return portCard;
                  }
                  if (state.state == _PortBookingState.busy) {
                    return InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () {
                        setState(() {
                          _selectedPortNumber = port.portNumber;
                          _selectedStart = null;
                          _selectedAvailableUntil = null;
                          _selectedMaxTargetPercent = null;
                          _queueMode = true;
                          _inlineMessage = _busyPortMessage(state);
                        });
                      },
                      child: portCard,
                    );
                  }
                  return InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () {
                      setState(() {
                        _selectedPortNumber = port.portNumber;
                        _selectedStart = null;
                        _selectedAvailableUntil = null;
                        _selectedMaxTargetPercent = null;
                        _queueMode = false;
                        _inlineMessage = null;
                      });
                    },
                    child: portCard,
                  );
                }).toList(),
              ),
              if (selectedState != null) ...[
                const SizedBox(height: 12),
                Text(
                  _selectedPortPaused
                      ? '${selectedState.port.label}: ${_pausedPortLabel(selectedState.port)}'
                      : '${selectedState.port.label}: ${_portStateLabel(selectedState)}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: _selectedPortPaused
                        ? const Color(0xFFB42318)
                        : _portStateColor(selectedState),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (showQueueToggle && !_selectedPortPaused) ...[
                const SizedBox(height: 16),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment<bool>(
                      value: false,
                      label: Text('Schedule'),
                      icon: Icon(Icons.schedule),
                    ),
                    ButtonSegment<bool>(
                      value: true,
                      label: Text('Queue'),
                      icon: Icon(Icons.queue),
                    ),
                  ],
                  selected: {_queueMode},
                  onSelectionChanged: (value) {
                    setState(() {
                      _queueMode = value.first;
                    });
                  },
                ),
              ],
              const SizedBox(height: 16),
              if (!_queueMode) ...[
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _selectedPortPaused ? null : _pickTime,
                        icon: const Icon(Icons.schedule),
                        label: Text(_timeLabel ?? 'Select Time'),
                      ),
                    ),
                  ],
                ),
                if (_selectedAvailableUntil != null &&
                    _selectedMaxTargetPercent != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    'This port is free until ${_formatDateTime(_selectedAvailableUntil!)}. Max target ${_selectedMaxTargetPercent}%.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ] else if (_selectedStart != null && _scheduleLoading) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Checking this port availability...',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ] else ...[
                Text(
                  'You will join the queue for ${selectedState?.port.label ?? 'this port'} and keep your booking on that same connector.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 16),
              Text(
                'Current Battery: $_currentPercent%',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Slider(
                value: _currentPercent.toDouble(),
                max: 99,
                divisions: 99,
                onChangeEnd: (_) {
                  if (!_queueMode) {
                    _recomputeSelectedSlotLimits();
                  }
                },
                onChanged: (value) {
                  setState(() {
                    _currentPercent = value.round();
                    _inlineMessage = null;
                    if (_targetPercent <= _currentPercent) {
                      _targetPercent = (_currentPercent + 1).clamp(1, 100);
                    }
                  });
                },
              ),
              Text(
                'Target Battery: $_targetPercent%',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Slider(
                value: _targetPercent.clamp(1, 100).toDouble(),
                min: 1,
                max: 100,
                divisions: 99,
                onChanged: (value) {
                  final proposed = value.round().clamp(1, 100);
                  final next = proposed.clamp(minTarget, effectiveMaxTarget);
                  setState(() {
                    _targetPercent = next;
                    _inlineMessage = null;
                  });
                },
              ),
              if (!_queueMode && _selectedStart != null) ...[
                Text(
                  isTimeLimited
                      ? 'Limited by the next booking on this port: max ${effectiveMaxTarget}%'
                      : 'Minimum target: $minTarget%',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _batteryController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (_) {
                  if (_inlineMessage != null) {
                    setState(() {
                      _inlineMessage = null;
                    });
                  }
                },
                decoration: const InputDecoration(
                  labelText: 'Battery Capacity (kWh)',
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: (_submitting || _selectedPortPaused)
                      ? null
                      : _submit,
                  child: _submitting
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              Colors.white,
                            ),
                          ),
                        )
                      : Text(
                          _selectedPortPaused
                              ? 'Port Paused'
                              : _queueMode
                              ? 'Join Selected Port Queue'
                              : 'Confirm Port Booking',
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
