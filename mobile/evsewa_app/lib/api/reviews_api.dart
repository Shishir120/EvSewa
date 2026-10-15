import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';
import '../models/review.dart';

Future<List<Review>> fetchReviews(int stationId) async {
  try {
    final response = await http.get(
      Uri.parse('$apiBaseUrl/stations/$stationId/reviews'),
    );
    if (response.statusCode != 200) return [];
    final data = jsonDecode(response.body) as List<dynamic>;
    return data.map((e) => Review.fromJson(e as Map<String, dynamic>)).toList();
  } catch (_) {
    return [];
  }
}

Future<Review?> addReview({
  required String token,
  required int stationId,
  required int rating,
  String? comment,
}) async {
  try {
    final response = await http.post(
      Uri.parse('$apiBaseUrl/stations/$stationId/reviews'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'rating': rating,
        'comment': comment,
      }),
    );
    if (response.statusCode != 200) return null;
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return Review.fromJson(data);
  } catch (_) {
    return null;
  }
}

