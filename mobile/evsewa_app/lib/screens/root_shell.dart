import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/auth_controller.dart';
import '../state/shell_navigation.dart';
import '../widgets/notification_coordinator.dart';
import 'bookings_screen.dart';
import 'profile_screen.dart';
import 'stations_screen.dart';

class RootShell extends StatefulWidget {
  const RootShell({super.key});

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> {
  int _index = 0;

  final _screens = const [StationsScreen(), BookingsScreen(), ProfileScreen()];

  @override
  void initState() {
    super.initState();
    ShellNavigation.tabIndex.addListener(_handleTabRequest);
  }

  @override
  void dispose() {
    ShellNavigation.tabIndex.removeListener(_handleTabRequest);
    super.dispose();
  }

  void _handleTabRequest() {
    final nextIndex = ShellNavigation.tabIndex.value;
    if (!mounted || nextIndex == _index) return;
    setState(() => _index = nextIndex);
  }

  @override
  Widget build(BuildContext context) {
    final token = context.watch<AuthController>().token;
    return Scaffold(
      body: Stack(
        children: [
          IndexedStack(index: _index, children: _screens),
          if (token != null) NotificationCoordinator(token: token),
        ],
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _index,
        onTap: (value) => setState(() => _index = value),
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.home_outlined),
            label: 'Home',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.bookmark_border),
            label: 'My Booking',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.person_outline),
            label: 'Account',
          ),
        ],
      ),
    );
  }
}
