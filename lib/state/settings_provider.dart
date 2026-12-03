import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/local_database.dart';
import '../domain/models.dart';
import 'ledger_providers.dart';

class SettingsState {
  const SettingsState({
    this.themeMode = ThemeMode.system,
    this.defaultCurrency = 'USD',
    this.displayName = '',
    this.isLoaded = false,
  });

  final ThemeMode themeMode;
  final String defaultCurrency;
  final String displayName;
  final bool isLoaded;

  SettingsState copyWith({
    ThemeMode? themeMode,
    String? defaultCurrency,
    String? displayName,
    bool? isLoaded,
  }) {
    return SettingsState(
      themeMode: themeMode ?? this.themeMode,
      defaultCurrency: defaultCurrency ?? this.defaultCurrency,
      displayName: displayName ?? this.displayName,
      isLoaded: isLoaded ?? this.isLoaded,
    );
  }
}

class SettingsNotifier extends StateNotifier<SettingsState> {
  SettingsNotifier(this._db) : super(const SettingsState()) {
    load();
  }

  static const String themeModeKey = 'theme_mode';
  static const String defaultCurrencyKey = 'default_currency';
  static const String displayNameKey = 'display_name';

  static final RegExp _isoCurrencyRegex = RegExp(r'^[A-Z]{3}$');

  final LocalDatabase _db;

  Future<void> load() async {
    try {
      final rawTheme = await _db.getSetting(themeModeKey);
      final rawCurrency = await _db.getSetting(defaultCurrencyKey);
      final rawDisplayName = await _db.getSetting(displayNameKey);

      final parsedTheme = _parseThemeMode(rawTheme);
      final normalizedCurrency = rawCurrency?.trim().toUpperCase() ?? '';
      final resolvedCurrency = _isoCurrencyRegex.hasMatch(normalizedCurrency)
          ? normalizedCurrency
          : 'USD';

      if (!mounted) return;
      state = state.copyWith(
        themeMode: parsedTheme,
        defaultCurrency: resolvedCurrency,
        displayName: rawDisplayName?.trim() ?? '',
        isLoaded: true,
      );
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(isLoaded: true);
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    await _db.setSetting(themeModeKey, _serializeThemeMode(mode));
    if (!mounted) return;
    state = state.copyWith(themeMode: mode);
  }

  Future<void> setDefaultCurrency(
    String currency, {
    String? activeUserId,
  }) async {
    final normalized = currency.trim().toUpperCase();
    if (!_isoCurrencyRegex.hasMatch(normalized)) {
      throw FormatException('Invalid ISO currency code: $currency');
    }

    await _db.setSetting(defaultCurrencyKey, normalized);

    final normalizedUserId = activeUserId?.trim().toLowerCase();
    if (normalizedUserId != null && normalizedUserId.isNotEmpty) {
      final existing = await _db.getUserById(normalizedUserId);
      if (existing != null) {
        await _db.upsertUser(
          AppUser(
            id: existing.id,
            email: existing.email,
            displayName: existing.displayName,
            avatarUrl: existing.avatarUrl,
            defaultCurrency: normalized,
          ),
        );
      }
    }

    if (!mounted) return;
    state = state.copyWith(defaultCurrency: normalized);
  }

  Future<void> setDisplayName(
    String displayName, {
    required String activeUserId,
    String? email,
    String? avatarUrl,
  }) async {
    final trimmed = displayName.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Display name cannot be empty');
    }

    await _db.setSetting(displayNameKey, trimmed);

    final normalizedId = activeUserId.trim().toLowerCase();
    if (normalizedId.isNotEmpty) {
      final existing = await _db.getUserById(normalizedId);
      final resolvedEmail =
          (email ?? existing?.email ?? normalizedId).trim().toLowerCase();
      await _db.upsertUser(
        AppUser(
          id: normalizedId,
          email: resolvedEmail,
          displayName: trimmed,
          avatarUrl: avatarUrl ?? existing?.avatarUrl,
          defaultCurrency: state.defaultCurrency,
        ),
      );
    }

    if (!mounted) return;
    state = state.copyWith(displayName: trimmed);
  }

  static ThemeMode _parseThemeMode(String? raw) {
    switch (raw) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      case 'system':
      default:
        return ThemeMode.system;
    }
  }

  static String _serializeThemeMode(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.light:
        return 'light';
      case ThemeMode.dark:
        return 'dark';
      case ThemeMode.system:
        return 'system';
    }
  }
}

final settingsProvider = StateNotifierProvider<SettingsNotifier, SettingsState>(
  (ref) => SettingsNotifier(ref.watch(localDbProvider)),
);
