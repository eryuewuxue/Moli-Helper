import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../data/library_repository.dart';

/// Recent shelf searches, shared by the search page and persisted in
/// app_settings (no schema change, no destructive migration).
class SearchHistoryStore extends ChangeNotifier {
  SearchHistoryStore._();

  static final SearchHistoryStore instance = SearchHistoryStore._();
  static const settingKey = 'shelf_search_history_v1';
  static const _limit = 20;

  LibraryRepository? _repository;
  List<String> _terms = const [];

  List<String> get terms => List.unmodifiable(_terms);

  Future<void> load(LibraryRepository repository) async {
    _repository = repository;
    try {
      final raw = await repository.getSetting(settingKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        _terms = [
          for (final term in decoded)
            if (term is String && term.trim().isNotEmpty) term.trim(),
        ].take(_limit).toList(growable: false);
        notifyListeners();
      }
    } catch (_) {
      // A corrupt history must never block search.
    }
  }

  Future<void> add(String term) async {
    final value = term.trim();
    if (value.isEmpty) return;
    _terms = [
      value,
      ..._terms.where((existing) => existing != value),
    ].take(_limit).toList(growable: false);
    notifyListeners();
    await _save();
  }

  Future<void> remove(String term) => removeMany([term]);

  /// 批量删除（历史多选删除）：一次通知、一次落盘。
  Future<void> removeMany(Iterable<String> terms) async {
    final drop = terms.toSet();
    if (drop.isEmpty) return;
    final next = _terms.where((existing) => !drop.contains(existing)).toList();
    if (next.length == _terms.length) return;
    _terms = List.unmodifiable(next);
    notifyListeners();
    await _save();
  }

  Future<void> clear() async {
    if (_terms.isEmpty) return;
    _terms = const [];
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    try {
      await _repository?.setSetting(settingKey, jsonEncode(_terms));
    } catch (_) {
      // Search remains usable even when preferences cannot be written.
    }
  }
}
