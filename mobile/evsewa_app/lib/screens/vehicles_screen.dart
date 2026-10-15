import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:image_picker/image_picker.dart';

import '../api/vehicles_api.dart';
import '../config.dart';
import '../models/vehicle.dart';
import '../state/auth_controller.dart';
import '../state/user_data_controller.dart';
import '../theme.dart';

class VehiclesScreen extends StatefulWidget {
  const VehiclesScreen({super.key});

  @override
  State<VehiclesScreen> createState() => _VehiclesScreenState();
}

class _VehiclesScreenState extends State<VehiclesScreen> {
  bool _loading = true;
  List<Vehicle> _vehicles = [];
  List<String> _typeOptions = const ['car'];
  List<String> _connectorOptions = const ['type2', 'ccs2'];

  @override
  void initState() {
    super.initState();
    _loadTypeOptions();
    _load();
  }

  Future<void> _loadTypeOptions() async {
    final options = await fetchVehicleTypeOptions();
    final connectors = await fetchConnectorOptions();
    if (!mounted) return;
    setState(() {
      _typeOptions = options;
      _connectorOptions = connectors;
    });
  }

  Future<void> _load() async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final data = await fetchVehicles(token);
    if (!mounted) return;
    setState(() {
      _vehicles = data;
      _loading = false;
    });
  }

  Future<void> _addVehicle() async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final modelController = TextEditingController();
    String selectedType = _typeOptions.first;
    String? selectedConnector =
        _connectorOptions.isNotEmpty ? _connectorOptions.first : null;
    String? photoPath;
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Add Vehicle'),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Vehicle Type',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _typeOptions
                        .map(
                          (type) => ChoiceChip(
                            label: Text(type.toUpperCase()),
                            selected: selectedType == type,
                            onSelected: (_) {
                              setDialogState(() => selectedType = type);
                            },
                          ),
                        )
                        .toList(),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: modelController,
                    decoration: const InputDecoration(labelText: 'Car Model'),
                  ),
                  const SizedBox(height: 8),
                  ..._connectorOptions.map(
                    (item) => RadioListTile<String>(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: item,
                      groupValue: selectedConnector,
                      onChanged: (value) {
                        setDialogState(() => selectedConnector = value);
                      },
                      title: Text(item.toUpperCase()),
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final picker = ImagePicker();
                      final image =
                          await picker.pickImage(source: ImageSource.gallery);
                      if (image == null) return;
                      setDialogState(() => photoPath = image.path);
                    },
                    icon: const Icon(Icons.photo_camera),
                    label: Text(
                      photoPath == null ? 'Upload Car Photo' : 'Photo Selected',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (result != true) return;
    if (modelController.text.trim().isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Model is required.')),
      );
      return;
    }
    final created = await addVehicle(
      token: token,
      type: selectedType,
      model: modelController.text.trim(),
      connectorTypes: selectedConnector,
    );
    if (!mounted) return;
    if (created == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Failed to add vehicle')),
      );
      return;
    }
    if (photoPath != null) {
      await uploadVehiclePhoto(
        token: token,
        vehicleId: created.id,
        filePath: photoPath!,
      );
    }
    await _load();
    if (!mounted) return;
    context.read<UserDataController>().markUpdated();
  }

  Future<void> _deleteVehicle(int id) async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final ok = await deleteVehicle(token: token, vehicleId: id);
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Failed to delete vehicle')),
      );
      return;
    }
    await _load();
    if (!mounted) return;
    context.read<UserDataController>().markUpdated();
  }

  Future<void> _uploadPhoto(Vehicle vehicle) async {
    final token = context.read<AuthController>().token;
    if (token == null) return;
    final picker = ImagePicker();
    final image = await picker.pickImage(source: ImageSource.gallery);
    if (image == null) return;
    final updated = await uploadVehiclePhoto(
      token: token,
      vehicleId: vehicle.id,
      filePath: image.path,
    );
    if (!mounted) return;
    if (updated == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Upload failed')),
      );
      return;
    }
    await _load();
    if (!mounted) return;
    context.read<UserDataController>().markUpdated();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Car Details'),
        actions: [
          IconButton(
            onPressed: _addVehicle,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: _vehicles.length,
              separatorBuilder: (_, __) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final vehicle = _vehicles[index];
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
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 20,
                          backgroundColor: AppTheme.primary.withOpacity(0.12),
                          backgroundImage: vehicle.imagePath != null
                              ? NetworkImage('$apiBaseUrl/${vehicle.imagePath}')
                              : null,
                          child: vehicle.imagePath == null
                              ? const Icon(Icons.directions_car,
                                  color: AppTheme.primary)
                              : null,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                            Text(
                              '${vehicle.type} ${vehicle.model}',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              vehicle.connectorTypes ?? 'No connectors',
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurface
                                        .withOpacity(0.7),
                                  ),
                            ),
                          ],
                        ),
                      ),
                        IconButton(
                          onPressed: () => _uploadPhoto(vehicle),
                          icon: const Icon(Icons.photo_camera),
                        ),
                        IconButton(
                          onPressed: () => _deleteVehicle(vehicle.id),
                          icon: const Icon(Icons.delete_outline),
                        ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}
