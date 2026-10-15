class UserProfile {
  UserProfile({
    required this.id,
    required this.fullName,
    required this.email,
    required this.phone,
    this.profilePicture,
  });

  final int id;
  final String fullName;
  final String email;
  final String? phone;
  final String? profilePicture;

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      id: json['id'] as int,
      fullName: (json['full_name'] ?? '').toString(),
      email: (json['email'] ?? '').toString(),
      phone: json['phone']?.toString(),
      profilePicture: json['profile_picture']?.toString(),
    );
  }
}
