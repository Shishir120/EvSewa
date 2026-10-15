import 'package:flutter/foundation.dart';

class UserDataController extends ChangeNotifier {
  int _version = 0;

  int get version => _version;

  void markUpdated() {
    _version++;
    notifyListeners();
  }
}
