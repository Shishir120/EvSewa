import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../api/profile_api.dart';
import '../api/vehicles_api.dart';
import '../state/auth_controller.dart';
import '../state/user_data_controller.dart';
import '../theme.dart';
import 'login_screen.dart';
import 'root_shell.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({
    super.key,
    this.returnToLoginAfterSetup = false,
    this.initialEmail,
  });

  final bool returnToLoginAfterSetup;
  final String? initialEmail;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _picker = ImagePicker();
  final _modelController = TextEditingController();
  bool _uploading = false;
  List<String> _typeOptions = const ['car'];
  String _selectedType = 'car';
  List<String> _connectorOptions = const ['type2', 'ccs2'];
  String? _selectedConnector;
  String? _vehiclePhotoPath;
  bool _profilePhotoUploaded = false;
  String? _savedVehicleSummary;

  @override
  void initState() {
    super.initState();
    _loadTypeOptions();
  }

  @override
  void dispose() {
    _modelController.dispose();
    super.dispose();
  }

  Future<void> _loadTypeOptions() async {
    final options = await fetchVehicleTypeOptions();
    final connectors = await fetchConnectorOptions();
    if (!mounted) return;
    setState(() {
      _typeOptions = options;
      if (!_typeOptions.contains(_selectedType)) {
        _selectedType = _typeOptions.first;
      }
      _connectorOptions = connectors;
      _selectedConnector ??= _connectorOptions.isNotEmpty
          ? _connectorOptions.first
          : null;
    });
  }

  Future<void> _pickProfilePhoto() async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final image = await _picker.pickImage(source: ImageSource.gallery);
    if (image == null) return;
    setState(() => _uploading = true);
    final ok = await uploadProfilePhoto(token, image.path);
    if (!mounted) return;
    setState(() {
      _uploading = false;
      _profilePhotoUploaded = ok;
    });
    if (ok) {
      context.read<UserDataController>().markUpdated();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Profile photo uploaded')));
    }
  }

  Future<void> _pickVehiclePhoto() async {
    final image = await _picker.pickImage(source: ImageSource.gallery);
    if (!mounted || image == null) return;
    setState(() {
      _vehiclePhotoPath = image.path;
    });
  }

  Future<void> _saveVehicle() async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final model = _modelController.text.trim();
    if (model.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vehicle model is required.')),
      );
      return;
    }
    final created = await addVehicle(
      token: token,
      type: _selectedType,
      model: model,
      connectorTypes: _selectedConnector,
    );
    if (!mounted) return;
    if (created == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Failed to save vehicle')));
      return;
    }
    if (_vehiclePhotoPath != null) {
      await uploadVehiclePhoto(
        token: token,
        vehicleId: created.id,
        filePath: _vehiclePhotoPath!,
      );
    }
    if (!mounted) return;
    setState(() {
      _savedVehicleSummary =
          '${_selectedType.toUpperCase()} - $model${_selectedConnector == null ? '' : ' - ${_selectedConnector!.toUpperCase()}'}';
    });
    context.read<UserDataController>().markUpdated();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Vehicle saved')));
  }

  Future<void> _finish() async {
    if (widget.returnToLoginAfterSetup) {
      await context.read<AuthController>().logout();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(
          builder: (_) => LoginScreen(initialEmail: widget.initialEmail),
        ),
        (route) => false,
      );
      return;
    }
    Navigator.of(
      context,
    ).pushReplacement(MaterialPageRoute(builder: (_) => const RootShell()));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Set Up Profile'),
        actions: [TextButton(onPressed: _finish, child: const Text('Skip'))],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Add a profile photo',
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          ElevatedButton.icon(
            onPressed: _uploading ? null : _pickProfilePhoto,
            icon: Icon(
              _profilePhotoUploaded ? Icons.check_circle : Icons.photo_camera,
            ),
            label: Text(
              _uploading
                  ? 'Uploading...'
                  : _profilePhotoUploaded
                  ? 'Photo Uploaded'
                  : 'Upload Photo',
            ),
          ),
          if (_profilePhotoUploaded) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.primary.withOpacity(0.08),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  const Icon(Icons.check_circle, color: AppTheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Your profile photo has been uploaded successfully.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 24),
          Text(
            'Add your vehicle',
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          Text(
            'Vehicle Type',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _typeOptions
                .map(
                  (type) => ChoiceChip(
                    label: Text(type.toUpperCase()),
                    selected: _selectedType == type,
                    onSelected: (_) => setState(() => _selectedType = type),
                  ),
                )
                .toList(),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _modelController,
            decoration: const InputDecoration(labelText: 'Car Model'),
          ),
          const SizedBox(height: 10),
          Text(
            'Connector Type',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          ),
          ..._connectorOptions.map(
            (item) => RadioListTile<String>(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: item,
              groupValue: _selectedConnector,
              onChanged: (value) => setState(() => _selectedConnector = value),
              title: Text(item.toUpperCase()),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _pickVehiclePhoto,
                icon: const Icon(Icons.directions_car),
                label: Text(
                  _vehiclePhotoPath == null
                      ? 'Upload Car Photo'
                      : 'Change Car Photo',
                ),
              ),
              if (_vehiclePhotoPath != null) ...[
                const SizedBox(width: 10),
                const Text(
                  'Selected',
                  style: TextStyle(color: AppTheme.accent),
                ),
              ],
            ],
          ),
          if (_vehiclePhotoPath != null) ...[
            const SizedBox(height: 10),
            Text(
              'Car photo selected and ready to upload when you save the vehicle.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 16),
          ElevatedButton(
            onPressed: _saveVehicle,
            child: const Text('Save Vehicle'),
          ),
          if (_savedVehicleSummary != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.primary.withOpacity(0.08),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.directions_car_filled,
                    color: AppTheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Vehicle saved',
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _savedVehicleSummary!,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          OutlinedButton(
            onPressed: _finish,
            child: Text(
              widget.returnToLoginAfterSetup
                  ? 'Continue to Login'
                  : 'Continue to App',
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'You can edit these later in your profile.',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppTheme.mutedOf(context)),
          ),
        ],
      ),
    );
  }
}
