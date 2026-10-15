class Vehicle {
  Vehicle({
    required this.id,
    required this.type,
    required this.model,
    this.connectorTypes,
    this.imagePath,
  });

  final int id;
  final String type;
  final String model;
  final String? connectorTypes;
  final String? imagePath;

  factory Vehicle.fromJson(Map<String, dynamic> json) {
    return Vehicle(
      id: json['id'] as int,
      type: (json['type'] ?? '').toString(),
      model: (json['model'] ?? '').toString(),
      connectorTypes: json['connector_types']?.toString(),
      imagePath: json['image_path']?.toString(),
    );
  }
}
