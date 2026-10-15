class Reservation {
  Reservation({
    required this.id,
    required this.stationId,
    required this.startTime,
    required this.endTime,
    required this.status,
    this.currentPercent,
    this.targetPercent,
    this.requestedKwh,
    this.estimatedPrice,
    this.slotType,
    this.portNumber,
    this.portLabel,
    this.queuePosition,
    this.queueAhead,
  });

  final int id;
  final int stationId;
  final DateTime startTime;
  final DateTime endTime;
  final String status;
  final int? currentPercent;
  final int? targetPercent;
  final double? requestedKwh;
  final double? estimatedPrice;
  final String? slotType;
  final int? portNumber;
  final String? portLabel;
  final int? queuePosition;
  final int? queueAhead;

  factory Reservation.fromJson(Map<String, dynamic> json) {
    return Reservation(
      id: json['id'] as int,
      stationId: json['station_id'] as int,
      startTime: DateTime.parse(json['start_time'] as String),
      endTime: DateTime.parse(json['end_time'] as String),
      status: (json['status'] ?? 'upcoming').toString(),
      currentPercent: (json['current_percent'] as num?)?.toInt(),
      targetPercent: (json['target_percent'] as num?)?.toInt(),
      requestedKwh: (json['requested_kwh'] as num?)?.toDouble(),
      estimatedPrice: (json['estimated_price'] as num?)?.toDouble(),
      slotType: json['slot_type']?.toString(),
      portNumber: (json['port_number'] as num?)?.toInt(),
      portLabel: json['port_label']?.toString(),
      queuePosition: (json['queue_position'] as num?)?.toInt(),
      queueAhead: (json['queue_ahead'] as num?)?.toInt(),
    );
  }

  bool get isActive =>
      DateTime.now().isAfter(startTime) && DateTime.now().isBefore(endTime);
}
