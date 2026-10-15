import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../config.dart';
import '../models/station.dart';
import '../models/review.dart';
import '../state/stations_controller.dart';
import '../state/user_data_controller.dart';
import '../theme.dart';
import '../widgets/reserve_sheet.dart';
import 'package:http/http.dart' as http;
import '../api/reviews_api.dart';
import '../api/profile_api.dart';
import 'navigation_screen.dart';

class StationDetailScreen extends StatefulWidget {
  const StationDetailScreen({
    super.key,
    required this.station,
    required this.token,
    this.hasUserBooking = false,
  });

  final Station station;
  final String? token;
  final bool hasUserBooking;

  @override
  State<StationDetailScreen> createState() => _StationDetailScreenState();
}

class _StationDetailScreenState extends State<StationDetailScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  List<dynamic> _queue = [];
  bool _queueLoading = true;
  Timer? _ticker;
  List<Review> _reviews = [];
  bool _reviewsLoading = true;
  late bool _hasUserBooking;
  int? _myReservationId;
  WebSocketChannel? _bookingChannel;
  StreamSubscription? _bookingSubscription;
  DateTime _lastQueueReloadAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastAutoQueueReloadAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _hasUserBooking = widget.hasUserBooking;
    _tabController = TabController(length: 3, vsync: this);
    _loadQueue();
    _loadMyReservation();
    _loadReviews();
    _connectBookingSocket();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {});
      }
      final now = DateTime.now();
      if (now.difference(_lastAutoQueueReloadAt).inSeconds >= 5) {
        _lastAutoQueueReloadAt = now;
        _loadQueue();
      }
    });
  }

  @override
  void dispose() {
    _bookingSubscription?.cancel();
    _bookingChannel?.sink.close();
    _ticker?.cancel();
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadQueue() async {
    try {
      final response = await http.get(
        Uri.parse('$apiBaseUrl/stations/${widget.station.id}/queue'),
      );
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as List<dynamic>;
        if (!mounted) return;
        setState(() {
          _queue = data;
          _queueLoading = false;
        });
        return;
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _queueLoading = false;
    });
  }

  Future<void> _loadReviews() async {
    final data = await fetchReviews(widget.station.id);
    if (!mounted) return;
    setState(() {
      _reviews = data;
      _reviewsLoading = false;
    });
  }

  Future<void> _loadMyReservation() async {
    final token = widget.token;
    if (token == null) return;
    final items = await fetchReservations(token);
    if (!mounted) return;
    final now = DateTime.now();
    final candidates =
        items
            .where(
              (r) =>
                  r.stationId == widget.station.id &&
                  r.endTime.isAfter(now) &&
                  r.status != 'completed' &&
                  r.status != 'cancelled',
            )
            .toList()
          ..sort((a, b) => a.startTime.compareTo(b.startTime));
    setState(() {
      _myReservationId = candidates.isNotEmpty ? candidates.first.id : null;
      _hasUserBooking = _myReservationId != null;
    });
  }

  void _connectBookingSocket() {
    final token = widget.token;
    if (token == null) return;
    final uri = Uri.parse('$wsBaseUrl/ws/bookings?token=$token');
    _bookingChannel = WebSocketChannel.connect(uri);
    _bookingSubscription = _bookingChannel!.stream.listen(
      (event) {
        try {
          final payload = jsonDecode(event as String) as Map<String, dynamic>;
          final bookings = payload['bookings'] as List<dynamic>? ?? [];
          final affectsStation = bookings.any((item) {
            final map = item as Map<String, dynamic>;
            return map['station_id'] == widget.station.id;
          });
          if (affectsStation) {
            _reloadQueueAndMineThrottled();
          }
        } catch (_) {}
      },
      onError: (_) {},
      onDone: () {},
    );
  }

  void _reloadQueueAndMineThrottled() {
    final now = DateTime.now();
    if (now.difference(_lastQueueReloadAt).inMilliseconds < 1000) return;
    _lastQueueReloadAt = now;
    _loadQueue();
    _loadMyReservation();
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = context
        .watch<StationsController>()
        .snapshots[widget.station.id];
    final packed = snapshot?.packed ?? false;
    final paused = snapshot?.paused ?? false;
    final nextFree = snapshot?.nextSlotFreeInMinutes ?? 0;

    return Scaffold(
      appBar: AppBar(title: const Text('Station Details')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Image.network(
              'https://images.unsplash.com/photo-1517336714731-489689fd1ca8?auto=format&fit=crop&w=1200&q=80',
              height: 180,
              width: double.infinity,
              fit: BoxFit.cover,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            widget.station.name,
            style: Theme.of(
              context,
            ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            widget.station.location,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _InfoPill(icon: Icons.near_me, label: 'Nearby'),
              const SizedBox(width: 8),
              _InfoPill(
                icon: Icons.electric_bolt,
                label: '${widget.station.avgPowerKw} kW',
              ),
              const SizedBox(width: 8),
              _InfoPill(
                icon: Icons.access_time,
                label: paused
                    ? 'Closed'
                    : packed
                    ? '~${nextFree.toStringAsFixed(0)} min'
                    : 'Available',
                accent: paused
                    ? const Color(0xFFD92D20)
                    : packed
                    ? const Color(0xFFD92D20)
                    : AppTheme.accent,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _openDirections(context, widget.station),
                  icon: const Icon(Icons.navigation),
                  label: const Text('Get Direction'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  onPressed: (widget.token == null || _hasUserBooking || paused)
                      ? null
                      : () async {
                          final success = await showModalBottomSheet<bool>(
                            context: context,
                            isScrollControlled: true,
                            shape: const RoundedRectangleBorder(
                              borderRadius: BorderRadius.vertical(
                                top: Radius.circular(24),
                              ),
                            ),
                            builder: (context) => ReserveSheet(
                              station: widget.station,
                              token: widget.token!,
                              stationPacked: packed,
                              livePorts: snapshot?.ports ?? const [],
                            ),
                          );
                          if (success == true && mounted) {
                            context.read<UserDataController>().markUpdated();
                            setState(() {
                              _hasUserBooking = true;
                            });
                            // Unblock UI feedback immediately; home/booking lists will refresh separately.
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Reservation confirmed'),
                              ),
                            );
                          }
                        },
                  child: Text(
                    _hasUserBooking
                        ? 'Already Reserved'
                        : (paused
                              ? 'Station Paused'
                              : (packed ? 'Join Queue' : 'Reserve Charger')),
                  ),
                ),
              ),
            ],
          ),
          if (_hasUserBooking) ...[
            const SizedBox(height: 8),
            Text(
              'You already have an active or upcoming booking.',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
            ),
          ],
          const SizedBox(height: 16),
          TabBar(
            controller: _tabController,
            tabs: const [
              Tab(text: 'Info'),
              Tab(text: 'Chargers'),
              Tab(text: 'Reviews'),
            ],
          ),
          SizedBox(
            height: 320,
            child: TabBarView(
              controller: _tabController,
              children: [
                _InfoTab(station: widget.station),
                _ChargersTab(
                  station: widget.station,
                  snapshot: snapshot,
                  packed: packed,
                  queue: _queue,
                  loadingQueue: _queueLoading,
                  myReservationId: _myReservationId,
                ),
                _ReviewsTab(
                  reviews: _reviews,
                  loading: _reviewsLoading,
                  onAdd: () async {
                    if (widget.token == null) return;
                    final result = await _showAddReview(context);
                    if (result == null) return;
                    final created = await addReview(
                      token: widget.token!,
                      stationId: widget.station.id,
                      rating: result.$1,
                      comment: result.$2,
                    );
                    if (created != null) {
                      await _loadReviews();
                    }
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<(int, String?)?> _showAddReview(BuildContext context) async {
    final controller = TextEditingController();
    int rating = 5;
    final result = await showDialog<(int, String?)>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Add Review'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<int>(
              value: rating,
              items: [1, 2, 3, 4, 5]
                  .map((r) => DropdownMenuItem(value: r, child: Text('$r')))
                  .toList(),
              onChanged: (value) => rating = value ?? 5,
              decoration: const InputDecoration(labelText: 'Rating'),
            ),
            TextField(
              controller: controller,
              decoration: const InputDecoration(labelText: 'Comment'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              final comment = controller.text.trim();
              Navigator.of(
                context,
              ).pop((rating, comment.isEmpty ? null : comment));
            },
            child: const Text('Submit'),
          ),
        ],
      ),
    );
    return result;
  }
}

class _InfoPill extends StatelessWidget {
  const _InfoPill({required this.icon, required this.label, this.accent});

  final IconData icon;
  final String label;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final color = accent ?? AppTheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(color: color, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

class _InfoTab extends StatelessWidget {
  const _InfoTab({required this.station});

  final Station station;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Text(
          'About',
          style: Theme.of(
            context,
          ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        Text(
          'Convenient EV charging with clean amenities and safe parking. '
          'Located at ${station.address.isNotEmpty ? station.address : station.location}.',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: station.amenities.isNotEmpty
              ? station.amenities
                    .map((amenity) => _InfoTag(label: amenity))
                    .toList()
              : [const _InfoTag(label: 'Parking')],
        ),
      ],
    );
  }
}

class _ChargersTab extends StatelessWidget {
  const _ChargersTab({
    required this.station,
    required this.snapshot,
    required this.packed,
    required this.queue,
    required this.loadingQueue,
    required this.myReservationId,
  });

  final Station station;
  final StationSnapshot? snapshot;
  final bool packed;
  final List<dynamic> queue;
  final bool loadingQueue;
  final int? myReservationId;

  @override
  Widget build(BuildContext context) {
    final ports = snapshot?.ports.isNotEmpty == true
        ? snapshot!.ports
        : (station.ports.isNotEmpty ? station.ports : station.plugs);
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        if (!_hideQueueForCurrentUser()) ...[
          Text(
            packed ? 'Port Schedule' : 'Upcoming Schedule',
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          _QueueGraphic(count: queue.length),
          const SizedBox(height: 8),
          if (loadingQueue)
            const LinearProgressIndicator(minHeight: 3)
          else if (queue.isEmpty)
            Text(
              packed ? 'No one in queue yet' : 'No upcoming bookings',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
            )
          else
            ...queue.map((item) {
              final pos = item['position']?.toString() ?? '-';
              final portLabel = item['port_label']?.toString() ?? 'Port';
              final startRaw = item['start_time']?.toString();
              final endRaw = item['end_time']?.toString();
              final start = _formatIso(startRaw);
              final end = _formatIso(endRaw);
              final statusRaw =
                  item['status']?.toString().toLowerCase() ?? 'upcoming';
              final timingLabel = _queueTimingLabel(
                startRaw,
                endRaw,
                statusRaw,
              );
              final statusTitle = statusRaw == 'current'
                  ? 'Charging in progress'
                  : 'Upcoming slot';
              final progress = _queueProgress(startRaw, endRaw);
              final currentPercent = (item['current_percent'] as num?)?.toInt();
              final targetPercent = (item['target_percent'] as num?)?.toInt();
              final reservationId = (item['reservation_id'] as num?)?.toInt();
              final isMine =
                  myReservationId != null && reservationId == myReservationId;
              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                  border: isMine
                      ? Border.all(color: AppTheme.primary, width: 1.5)
                      : null,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 12,
                      backgroundColor: AppTheme.accent.withOpacity(0.2),
                      child: Text(pos, style: const TextStyle(fontSize: 12)),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$portLabel - Position $pos - $statusTitle',
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          if (isMine)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                'Your booking on this port',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: AppTheme.primary,
                                      fontWeight: FontWeight.w600,
                                    ),
                              ),
                            ),
                          const SizedBox(height: 2),
                          Text(
                            statusRaw == 'current'
                                ? 'Ends at $end'
                                : 'Starts at $start',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: AppTheme.mutedOf(context)),
                          ),
                          if (currentPercent != null &&
                              targetPercent != null) ...[
                            const SizedBox(height: 2),
                            Text(
                              'Battery: $currentPercent% -> $targetPercent%',
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: AppTheme.mutedOf(context)),
                            ),
                          ],
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: LinearProgressIndicator(
                              value: progress,
                              minHeight: 7,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            timingLabel,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: AppTheme.mutedOf(context)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          const SizedBox(height: 16),
        ],
        Text(
          'Ports',
          style: Theme.of(
            context,
          ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 10),
        ...ports.map((port) {
          final paused = port.paused;
          final available = !paused && port.available && !port.packed;
          final statusColor = available
              ? const Color(0xFF027A48)
              : const Color(0xFFB42318);
          final statusText = paused
              ? 'Paused until ${port.pausedUntil != null ? _formatIso(port.pausedUntil!.toIso8601String()) : '--'}'
              : available
              ? 'Available'
              : (port.activeUntil != null
                    ? 'Busy until ${_formatIso(port.activeUntil!.toIso8601String())}'
                    : 'Busy');
          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(12),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.04),
                  blurRadius: 10,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            paused
                                ? Icons.pause_circle_filled
                                : Icons.ev_station,
                            size: 16,
                            color: paused
                                ? const Color(0xFFB42318)
                                : AppTheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              port.label,
                              style: Theme.of(context).textTheme.titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${port.plug.toUpperCase()} - ${port.power}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: AppTheme.mutedOf(context),
                        ),
                      ),
                      if (paused && port.pauseReason != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          port.pauseReason!,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: const Color(0xFFB42318),
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ],
                      if (port.activeChargePercent != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          'Live charge: ${port.activeChargePercent}%',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: AppTheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ],
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: available
                        ? const Color(0xFFE7F7ED)
                        : const Color(0xFFFDE8E8),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    statusText,
                    style: TextStyle(
                      color: statusColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          );
        }).toList(),
      ],
    );
  }

  bool _hideQueueForCurrentUser() {
    if (myReservationId == null || queue.isEmpty) return false;
    for (final item in queue) {
      final reservationId = (item['reservation_id'] as num?)?.toInt();
      if (reservationId != myReservationId) continue;
      final status = item['status']?.toString().toLowerCase() ?? '';
      final position = (item['position'] as num?)?.toInt();
      return status == 'current' || position == 1;
    }
    return false;
  }
}

class _QueueGraphic extends StatelessWidget {
  const _QueueGraphic({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    if (count == 0) {
      return Text(
        'Queue length: 0',
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
      );
    }
    final avatars = List.generate(
      count.clamp(1, 8),
      (index) => CircleAvatar(
        radius: 11,
        backgroundColor: AppTheme.accent,
        child: const Icon(Icons.directions_car, size: 12, color: Colors.white),
      ),
    );
    return Row(
      children: [
        Text(
          'Queue: $count',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
        ),
        const SizedBox(width: 10),
        ..._withLines(avatars),
        if (count > 8)
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: Text(
              '+${count - 8}',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
            ),
          ),
      ],
    );
  }

  List<Widget> _withLines(List<Widget> dots) {
    final widgets = <Widget>[];
    for (int i = 0; i < dots.length; i++) {
      widgets.add(dots[i]);
      if (i != dots.length - 1) {
        widgets.add(
          Container(
            width: 16,
            height: 2,
            color: AppTheme.accent.withOpacity(0.5),
            margin: const EdgeInsets.symmetric(horizontal: 2),
          ),
        );
      }
    }
    return widgets;
  }
}

Future<void> _openDirections(BuildContext context, Station station) async {
  await Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => NavigationScreen(station: station)));
}

String _formatIso(String? value) {
  if (value == null || value.isEmpty) return '-';
  try {
    final dt = DateTime.parse(value);
    final hour = dt.hour == 0
        ? 12
        : dt.hour > 12
        ? dt.hour - 12
        : dt.hour;
    final minute = dt.minute.toString().padLeft(2, '0');
    final period = dt.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $period';
  } catch (_) {
    return value;
  }
}

String _queueTimingLabel(String? startRaw, String? endRaw, String status) {
  if (startRaw == null || endRaw == null) return 'Time unavailable';
  try {
    final start = DateTime.parse(startRaw);
    final end = DateTime.parse(endRaw);
    final now = DateTime.now();
    if (status == 'current') {
      final diff = end.difference(now);
      if (diff.inSeconds <= 0) return 'Finishing now';
      return 'Finishes in ${diff.inMinutes}m ${diff.inSeconds % 60}s';
    }
    if (now.isBefore(start)) {
      final diff = start.difference(now);
      return 'Starts in ${diff.inMinutes}m ${diff.inSeconds % 60}s';
    }
    if (now.isAfter(end)) {
      return 'Completed';
    }
    return 'Preparing to start';
  } catch (_) {
    return 'Time unavailable';
  }
}

double _queueProgress(String? startRaw, String? endRaw) {
  if (startRaw == null || endRaw == null) return 0;
  try {
    final start = DateTime.parse(startRaw);
    final end = DateTime.parse(endRaw);
    final now = DateTime.now();
    if (now.isBefore(start)) return 0;
    if (now.isAfter(end)) return 1;
    final total = end.difference(start).inSeconds;
    if (total <= 0) return 0;
    final done = now.difference(start).inSeconds;
    return (done / total).clamp(0, 1);
  } catch (_) {
    return 0;
  }
}

class _ReviewsTab extends StatelessWidget {
  const _ReviewsTab({
    required this.reviews,
    required this.loading,
    required this.onAdd,
  });

  final List<Review> reviews;
  final bool loading;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Center(child: CircularProgressIndicator());
    }
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: OutlinedButton.icon(
            onPressed: onAdd,
            icon: const Icon(Icons.rate_review),
            label: const Text('Add Review'),
          ),
        ),
        const SizedBox(height: 8),
        if (reviews.isEmpty)
          Text(
            'No reviews yet',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          )
        else
          ...reviews.map((review) {
            return Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(12),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.04),
                    blurRadius: 10,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    review.userName?.isNotEmpty == true
                        ? review.userName!
                        : 'User #${review.userId}',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text('Rating: ${review.rating}/5'),
                  const SizedBox(height: 4),
                  Text(
                    review.comment?.isNotEmpty == true
                        ? review.comment!
                        : 'No comment',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: AppTheme.mutedOf(context),
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
      ],
    );
  }
}

class _InfoTag extends StatelessWidget {
  const _InfoTag({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
      ),
    );
  }
}
