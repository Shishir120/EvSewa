class StationPort {
  StationPort({
    required this.portNumber,
    required this.label,
    required this.plug,
    required this.power,
    required this.type,
    this.packed = false,
    this.available = true,
    this.paused = false,
    this.pausedUntil,
    this.pauseReason,
    this.activeReservationId,
    this.activeUntil,
    this.activeChargePercent,
  });

  final int portNumber;
  final String label;
  final String plug;
  final String power;
  final String type;
  final bool packed;
  final bool available;
  final bool paused;
  final DateTime? pausedUntil;
  final String? pauseReason;
  final int? activeReservationId;
  final DateTime? activeUntil;
  final int? activeChargePercent;

  factory StationPort.fromJson(Map<String, dynamic> json) {
    return StationPort(
      portNumber: (json['port_number'] as num?)?.toInt() ?? 1,
      label:
          (json['label'] ??
                  'Port ${(json['port_number'] as num?)?.toInt() ?? 1}')
              .toString(),
      plug: (json['plug'] ?? json['type'] ?? 'type2').toString(),
      power: (json['power'] ?? '').toString(),
      type: (json['type'] ?? json['plug'] ?? 'AC').toString(),
      packed: (json['packed'] as bool?) ?? false,
      available:
          (json['available'] as bool?) ?? !((json['packed'] as bool?) ?? false),
      paused: (json['paused'] as bool?) ?? false,
      pausedUntil: json['paused_until'] == null
          ? null
          : DateTime.tryParse(json['paused_until'].toString()),
      pauseReason: json['pause_reason']?.toString(),
      activeReservationId: (json['active_reservation_id'] as num?)?.toInt(),
      activeUntil: json['active_until'] == null
          ? null
          : DateTime.tryParse(json['active_until'].toString()),
      activeChargePercent: (json['active_charge_percent'] as num?)?.toInt(),
    );
  }
}

class Station {
  Station({
    required this.id,
    required this.name,
    required this.city,
    required this.province,
    required this.address,
    required this.telephone,
    required this.types,
    required this.latitude,
    required this.longitude,
    required this.plugs,
    required this.ports,
    required this.amenities,
    required this.numChargers,
    required this.slotTypes,
    required this.avgPowerKw,
    required this.pricePerKwh,
    required this.location,
    this.avgRating,
    this.reviewCount = 0,
  });

  final int id;
  final String name;
  final String city;
  final String province;
  final String address;
  final String telephone;
  final List<String> types;
  final double latitude;
  final double longitude;
  final List<StationPort> plugs;
  final List<StationPort> ports;
  final List<String> amenities;
  final int numChargers;
  final List<String> slotTypes;
  final double avgPowerKw;
  final double pricePerKwh;
  final String location;
  final double? avgRating;
  final int reviewCount;

  Station copyWith({double? avgRating, int? reviewCount}) {
    return Station(
      id: id,
      name: name,
      city: city,
      province: province,
      address: address,
      telephone: telephone,
      types: types,
      latitude: latitude,
      longitude: longitude,
      plugs: plugs,
      ports: ports,
      amenities: amenities,
      numChargers: numChargers,
      slotTypes: slotTypes,
      avgPowerKw: avgPowerKw,
      pricePerKwh: pricePerKwh,
      location: location,
      avgRating: avgRating ?? this.avgRating,
      reviewCount: reviewCount ?? this.reviewCount,
    );
  }

  factory Station.fromJson(Map<String, dynamic> json) {
    final portSource =
        (json['ports'] as List?) ?? (json['plugs'] as List?) ?? [];
    final ports = portSource
        .whereType<Map>()
        .map((e) => StationPort.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    return Station(
      id: json['id'] as int,
      name: (json['name'] ?? '').toString(),
      city: (json['city'] ?? '').toString(),
      province: (json['province'] ?? '').toString(),
      address: (json['address'] ?? '').toString(),
      telephone: (json['telephone'] ?? '').toString(),
      types: (json['types'] as List? ?? []).map((e) => e.toString()).toList(),
      latitude: (json['latitude'] as num?)?.toDouble() ?? 0,
      longitude: (json['longitude'] as num?)?.toDouble() ?? 0,
      plugs: ports,
      ports: ports,
      amenities: (json['amenities'] as List? ?? [])
          .map((e) => e.toString())
          .toList(),
      numChargers: (json['num_chargers'] as num?)?.toInt() ?? ports.length,
      slotTypes: (json['slot_types'] as List? ?? [])
          .map((e) => e.toString())
          .toList(),
      avgPowerKw: (json['avg_power_kw'] as num?)?.toDouble() ?? 0,
      pricePerKwh: (json['price_per_kwh'] as num?)?.toDouble() ?? 0,
      location: (json['location'] ?? '').toString(),
      avgRating: (json['avg_rating'] as num?)?.toDouble(),
      reviewCount: (json['review_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class StationSnapshot {
  StationSnapshot({
    required this.stationId,
    required this.activeReservations,
    required this.availableChargers,
    required this.packed,
    required this.occupancyPercent,
    required this.estimatedWaitMinutes,
    required this.nextSlotFreeInMinutes,
    required this.ports,
    this.activeChargePercent,
    this.queuedCount,
    this.paused = false,
    this.pausedUntil,
    this.pauseReason,
    this.avgRating,
    this.reviewCount,
  });

  final int stationId;
  final int activeReservations;
  final int availableChargers;
  final bool packed;
  final double occupancyPercent;
  final double estimatedWaitMinutes;
  final double nextSlotFreeInMinutes;
  final List<StationPort> ports;
  final int? activeChargePercent;
  final int? queuedCount;
  final bool paused;
  final DateTime? pausedUntil;
  final String? pauseReason;
  final double? avgRating;
  final int? reviewCount;

  factory StationSnapshot.fromJson(Map<String, dynamic> json) {
    final ports = (json['ports'] as List? ?? [])
        .whereType<Map>()
        .map((e) => StationPort.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    return StationSnapshot(
      stationId: json['station_id'] as int,
      activeReservations: (json['active_reservations'] as num?)?.toInt() ?? 0,
      availableChargers: (json['available_chargers'] as num?)?.toInt() ?? 0,
      packed: (json['packed'] as bool?) ?? false,
      occupancyPercent: (json['occupancy_percent'] as num?)?.toDouble() ?? 0,
      estimatedWaitMinutes:
          (json['estimated_wait_minutes'] as num?)?.toDouble() ?? 0,
      nextSlotFreeInMinutes:
          (json['next_slot_free_in_minutes'] as num?)?.toDouble() ?? 0,
      ports: ports,
      activeChargePercent: (json['active_charge_percent'] as num?)?.toInt(),
      queuedCount: (json['queued_count'] as num?)?.toInt(),
      paused: (json['paused'] as bool?) ?? false,
      pausedUntil: json['paused_until'] == null
          ? null
          : DateTime.tryParse(json['paused_until'].toString()),
      pauseReason: json['pause_reason']?.toString(),
      avgRating: (json['avg_rating'] as num?)?.toDouble(),
      reviewCount: (json['review_count'] as num?)?.toInt(),
    );
  }
}
