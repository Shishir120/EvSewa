import 'package:flutter/foundation.dart';

class ShellNavigation {
  static final ValueNotifier<int> tabIndex = ValueNotifier<int>(0);

  static void showTab(int index) {
    tabIndex.value = index;
  }

  static void showBookings() {
    showTab(1);
  }
}
