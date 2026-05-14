import 'package:flutter/material.dart';
import 'package:haka_comic/config/app_config.dart';

class SearchProvider with ChangeNotifier {
  static const historyLength = 20;
  final List<String> _history = [];
  bool _isLocal = false;

  List<String> get history => _history;

  bool get isLocal => _isLocal;
  set isLocal(bool value) {
    if (_isLocal != value) {
      _isLocal = value;
      notifyListeners();
    }
  }

  SearchProvider() {
    final history = AppConf().searchHistory;
    _history.addAll(history);
    _isLocal = AppConf().isLocalSearch;
    notifyListeners();
  }

  void add(String keyword) {
    if (_history.contains(keyword)) {
      _history.remove(keyword);
    }
    if (_history.length >= historyLength) {
      _history.removeLast();
    }
    _history.insert(0, keyword);
    notifyListeners();
  }

  void remove(String keyword) {
    _history.remove(keyword);
    notifyListeners();
  }

  void clear() {
    _history.clear();
    notifyListeners();
  }

  @override
  void notifyListeners() {
    super.notifyListeners();
    AppConf().searchHistory = _history;
    AppConf().isLocalSearch = _isLocal;
  }
}
