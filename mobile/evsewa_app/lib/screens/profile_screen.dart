import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../api/profile_api.dart';
import '../api/vehicles_api.dart';
import '../models/profile.dart';
import '../models/reservation.dart';
import '../state/auth_controller.dart';
import '../theme.dart';
import '../state/theme_controller.dart';
import '../state/user_data_controller.dart';
import '../state/notifications.dart';
import 'vehicles_screen.dart';
import 'change_password_screen.dart';
import '../config.dart';
import 'login_screen.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  UserProfile? _profile;
  bool _loading = true;
  bool _photoUploading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final profile = await fetchProfile(token);
    if (!mounted) return;
    setState(() {
      _profile = profile;
      _loading = false;
    });
  }

  Future<void> _updatePhone() async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final controller = TextEditingController(text: _profile?.phone ?? '');
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Update Phone'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(labelText: 'Phone number'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (result == null || result.isEmpty) return;
    final updated = await updatePhone(token, result);
    if (!mounted) return;
    if (updated == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Update failed')));
      return;
    }
    setState(() {
      _profile = updated;
    });
    context.read<UserDataController>().markUpdated();
  }

  Future<void> _updateName() async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final controller = TextEditingController(text: _profile?.fullName ?? '');
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Update Name'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: 'Full name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (result == null || result.isEmpty) return;
    final updated = await updateName(token, result);
    if (!mounted) return;
    if (updated == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Name update failed')));
      return;
    }
    setState(() {
      _profile = updated;
    });
    context.read<UserDataController>().markUpdated();
  }

  Future<void> _pickPhoto() async {
    final proceed = await _confirmAction(
      title: 'Change Photo',
      message: 'Do you want to change your profile photo?',
      confirmText: 'Change',
    );
    if (proceed != true) return;
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final picker = ImagePicker();
    final image = await picker.pickImage(source: ImageSource.gallery);
    if (image == null) return;
    setState(() {
      _photoUploading = true;
    });
    final ok = await uploadProfilePhoto(token, image.path);
    if (!mounted) return;
    setState(() {
      _photoUploading = false;
    });
    if (!ok) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Upload failed')));
      return;
    }
    await _load();
    if (!mounted) return;
    context.read<UserDataController>().markUpdated();
  }

  Future<void> _useDefaultPhoto() async {
    final proceed = await _confirmAction(
      title: 'Use Default Photo',
      message: 'Do you want to use the default profile photo?',
      confirmText: 'Use Default',
    );
    if (proceed != true) return;
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final updated = await clearProfilePhoto(token);
    if (!mounted) return;
    if (updated != null) {
      setState(() {
        _profile = updated;
      });
      context.read<UserDataController>().markUpdated();
    }
  }

  Future<void> _pickPrimaryCarPhoto() async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final vehicles = await fetchVehicles(token);
    if (!mounted) return;
    if (vehicles.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add a vehicle first from Car Details.')),
      );
      return;
    }
    final picker = ImagePicker();
    final image = await picker.pickImage(source: ImageSource.gallery);
    if (image == null) return;
    final updated = await uploadVehiclePhoto(
      token: token,
      vehicleId: vehicles.first.id,
      filePath: image.path,
    );
    if (!mounted) return;
    if (updated == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Car photo upload failed')));
      return;
    }
    context.read<UserDataController>().markUpdated();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Car photo updated')));
  }

  Future<void> _logout() async {
    final proceed = await _confirmAction(
      title: 'Log Out',
      message: 'Do you want to log out?',
      confirmText: 'Log Out',
    );
    if (proceed != true) return;
    final auth = context.read<AuthController>();
    await auth.logout();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  Future<void> _deleteAccount() async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final firstConfirm = await _confirmAction(
      title: 'Delete Account',
      message:
          'This will permanently delete your profile, bookings, and vehicles. Continue?',
      confirmText: 'Send OTP',
    );
    if (firstConfirm != true) return;
    final otpSent = await requestDeleteAccountOtp(token);
    if (!mounted) return;
    if (!otpSent) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Failed to send OTP')));
      return;
    }
    final otpController = TextEditingController();
    final otp = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Confirm Deletion'),
        content: TextField(
          controller: otpController,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Enter OTP from email'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () =>
                Navigator.of(context).pop(otpController.text.trim()),
            child: const Text('Delete Account'),
          ),
        ],
      ),
    );
    if (otp == null || otp.isEmpty) return;
    final ok = await deleteAccountWithOtp(token: token, otp: otp);
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Invalid or expired OTP')));
      return;
    }
    await context.read<AuthController>().logout();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  Future<void> _sendTestNotification() async {
    await NotificationService.showTestNotification();
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Test notification sent')));
  }

  Future<bool?> _confirmAction({
    required String title,
    required String message,
    required String confirmText,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(confirmText),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Account')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _ProfileHeader(
                  profile: _profile,
                  onPhotoTap: _pickPhoto,
                  loading: _photoUploading,
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: _useDefaultPhoto,
                    child: const Text('Use Default Photo'),
                  ),
                ),
                const SizedBox(height: 18),
                _SectionTitle('Settings'),
                const SizedBox(height: 8),
                _CardGroup(
                  children: [
                    _SettingTile(
                      icon: Icons.directions_car,
                      title: 'Car Details',
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const VehiclesScreen(),
                          ),
                        );
                      },
                    ),
                    _SettingTile(
                      icon: Icons.add_a_photo,
                      title: 'Car Photo',
                      subtitle: 'Update dashboard car image',
                      onTap: _pickPrimaryCarPhoto,
                    ),
                    _SettingTile(
                      icon: Icons.security,
                      title: 'Security',
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const ChangePasswordScreen(),
                          ),
                        );
                      },
                    ),
                    _SettingTile(
                      icon: Icons.badge_outlined,
                      title: 'Name',
                      subtitle: _profile?.fullName ?? 'Update name',
                      onTap: _updateName,
                    ),
                    _SettingTile(
                      icon: Icons.phone,
                      title: 'Phone Number',
                      subtitle: _profile?.phone ?? 'Add phone number',
                      onTap: _updatePhone,
                    ),
                    _SettingTile(
                      icon: Icons.notifications,
                      title: 'Notification',
                      subtitle: 'Local reminders and queue alerts',
                      trailing: Switch(value: true, onChanged: (_) {}),
                    ),
                    _SettingTile(
                      icon: Icons.notification_add_outlined,
                      title: 'Test Notification',
                      subtitle: 'Send a sample notification now',
                      onTap: _sendTestNotification,
                    ),
                    _SettingTile(
                      icon: Icons.history,
                      title: 'Charging History',
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const ChargingHistoryScreen(),
                          ),
                        );
                      },
                    ),
                    _SettingTile(
                      icon: Icons.palette,
                      title: 'Theme',
                      trailing: Switch(
                        value: context.watch<ThemeController>().isDark,
                        onChanged: (value) =>
                            context.read<ThemeController>().setDark(value),
                      ),
                    ),
                  ],
                ),
                _SectionTitle('Help'),
                const SizedBox(height: 8),
                _CardGroup(
                  children: [
                    _SettingTile(
                      icon: Icons.support_agent,
                      title: 'Support',
                      onTap: () {
                        _showInfo(context, 'Support', 'support@evsewa.app');
                      },
                    ),
                    _SettingTile(
                      icon: Icons.help_outline,
                      title: 'General FAQs',
                      onTap: () {
                        _showInfo(context, 'FAQs', 'Coming soon');
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _SettingTile(
                  icon: Icons.logout,
                  title: 'Log Out',
                  iconColor: const Color(0xFFD92D20),
                  onTap: _logout,
                ),
                _SettingTile(
                  icon: Icons.delete_forever_outlined,
                  title: 'Delete Account',
                  iconColor: const Color(0xFFD92D20),
                  onTap: _deleteAccount,
                ),
              ],
            ),
    );
  }
}

class _ProfileHeader extends StatelessWidget {
  const _ProfileHeader({required this.profile, this.onPhotoTap, this.loading});

  final UserProfile? profile;
  final VoidCallback? onPhotoTap;
  final bool? loading;

  @override
  Widget build(BuildContext context) {
    final name = profile?.fullName ?? 'User';
    final email = profile?.email ?? '';
    final phone = profile?.phone ?? 'Add phone';
    final photo = profile?.profilePicture;
    final photoUrl = photo != null ? '$apiBaseUrl/$photo' : null;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 16,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          CircleAvatar(
            radius: 42,
            backgroundColor: AppTheme.primary.withOpacity(0.12),
            backgroundImage: photoUrl != null ? NetworkImage(photoUrl) : null,
            child: loading == true
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : (photoUrl == null
                      ? const Icon(Icons.person, color: AppTheme.primary)
                      : null),
          ),
          const SizedBox(height: 12),
          Text(
            name,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 6),
          SelectableText(
            email,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: Theme.of(context).colorScheme.onSurface.withOpacity(0.8),
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                const Icon(Icons.email_outlined, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: SelectableText(
                    email,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withOpacity(0.85),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                const Icon(Icons.phone_outlined, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: SelectableText(
                    phone,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withOpacity(0.85),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: onPhotoTap,
            icon: const Icon(Icons.photo_camera),
            label: const Text('Change Photo'),
            style: OutlinedButton.styleFrom(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Text(
      title,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w600,
        color: AppTheme.mutedOf(context),
      ),
    );
  }
}

void _showInfo(BuildContext context, String title, String body) {
  showDialog(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

class _SettingTile extends StatelessWidget {
  const _SettingTile({
    required this.icon,
    required this.title,
    this.onTap,
    this.trailing,
    this.iconColor,
    this.subtitle,
  });

  final IconData icon;
  final String title;
  final VoidCallback? onTap;
  final Widget? trailing;
  final Color? iconColor;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 0),
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: Icon(icon, color: iconColor ?? AppTheme.primary, size: 18),
      ),
      title: Text(title),
      subtitle: subtitle != null ? Text(subtitle!) : null,
      trailing: trailing ?? const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}

class _CardGroup extends StatelessWidget {
  const _CardGroup({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 12,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(children: children),
    );
  }
}

class ChargingHistoryScreen extends StatefulWidget {
  const ChargingHistoryScreen({super.key});

  @override
  State<ChargingHistoryScreen> createState() => _ChargingHistoryScreenState();
}

class _ChargingHistoryScreenState extends State<ChargingHistoryScreen> {
  bool _loading = true;
  List<Reservation> _items = [];
  Map<int, String> _stationNames = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final items = await fetchChargingHistory(token);
    final stationNames = await fetchStationNames();
    if (!mounted) return;
    setState(() {
      _items = items;
      _stationNames = stationNames;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Charging History')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: _items.length,
              separatorBuilder: (_, __) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final item = _items[index];
                return Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.05),
                        blurRadius: 12,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _stationNames[item.stationId] ??
                            'Station #${item.stationId}',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Time: ${_formatTime(item.startTime)} - ${_formatTime(item.endTime)}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: AppTheme.mutedOf(context),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Energy: ${item.requestedKwh ?? 0} kWh',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: AppTheme.mutedOf(context),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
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
}
