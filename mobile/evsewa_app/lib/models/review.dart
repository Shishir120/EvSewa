class Review {
  Review({
    required this.id,
    required this.userId,
    this.userName,
    required this.stationId,
    required this.rating,
    this.comment,
    required this.createdAt,
  });

  final int id;
  final int userId;
  final String? userName;
  final int stationId;
  final int rating;
  final String? comment;
  final DateTime createdAt;

  factory Review.fromJson(Map<String, dynamic> json) {
    return Review(
      id: json['id'] as int,
      userId: json['user_id'] as int,
      userName: json['user_name']?.toString(),
      stationId: json['station_id'] as int,
      rating: json['rating'] as int,
      comment: json['comment']?.toString(),
      createdAt: DateTime.parse(json['created_at'] as String),
    );
  }
}
