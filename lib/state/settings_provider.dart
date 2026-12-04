import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/local_database.dart';
import '../data/reminder_service.dart';
import '../domain/models.dart';
import '../domain/payment_link_builder.dart';
import 'ledger_providers.dart';

class SettingsState {
  const SettingsState({
    this.themeMode = ThemeMode.system,
    this.defaultCurrency = 'USD',
    this.displayName = '',
    this.hideWidgetAmounts = false,
    this.paymentHandle = '',
    this.recurringRemindersEnabled = false,
    this.balanceDigestEnabled = false,
    this.balanceDigestCadenceDays = 7,
    this.isLoaded = false,
  });

  final ThemeMode themeMode;
  final String defaultCurrency;
  final String displayName;
  final bool hideWidgetAmounts;
  final String paymentHandle;
  final bool recurringRemindersEnabled;
  final bool balanceDigestEnabled;
  final int balanceDigestCadenceDays;
  final bool isLoaded;

  SettingsState copyWith({
    ThemeMode? themeMode,
    String? defaultCurrency,
    String? displayName,
    bool? hideWidgetAmounts,
    String? paymentHandle,
    bool? recurringRemindersEnabled,
    bool? balanceDigestEnabled,
    int? balanceDigestCadenceDays,
    bool? isLoaded,
  }) {
    return SettingsState(
      themeMode: themeMode ?? this.themeMode,
      defaultCurrency: defaultCurrency ?? this.defaultCurrency,
      displayName: displayName ?? this.displayName,
      hideWidgetAmounts: hideWidgetAmounts ?? this.hideWidgetAmounts,
      paymentHandle: paymentHandle ?? this.paymentHandle,
      recurringRemindersEnabled:
          recurringRemindersEnabled ?? this.recurringRemindersEnabled,
      balanceDigestEnabled: balanceDigestEnabled ?? this.balanceDigestEnabled,
      balanceDigestCadenceDays:
          balanceDigestCadenceDays ?? this.balanceDigestCadenceDays,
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
  static const String hideWidgetAmountsKey = 'hide_widget_amounts';
  static const String paymentHandleKey = 'payment_handle';
  static const String recurringRemindersEnabledKey =
      'recurring_reminders_enabled';
  static const String balanceDigestEnabledKey = 'balance_digest_enabled';
  static const String balanceDigestCadenceDaysKey =
      'balance_digest_cadence_days';

  static final RegExp _isoCurrencyRegex = RegExp(r'^[A-Z]{3}$');

  final LocalDatabase _db;

  Future<void> load() async {
    try {
      final rawTheme = await _db.getSetting(themeModeKey);
      final rawCurrency = await _db.getSetting(defaultCurrencyKey);
      final rawDisplayName = await _db.getSetting(displayNameKey);
      final rawHideWidget = await _db.getSetting(hideWidgetAmountsKey);
      final rawPaymentHandle = await _db.getSetting(paymentHandleKey);
      final rawRecurring = await _db.getSetting(recurringRemindersEnabledKey);
      final rawDigest = await _db.getSetting(balanceDigestEnabledKey);
      final rawCadence = await _db.getSetting(balanceDigestCadenceDaysKey);

      final recurringPref =
          await _getReminderPrefSafe(ReminderService.recurringPrefId);
      final digestPref =
          await _getReminderPrefSafe(ReminderService.balanceDigestPrefId);

      final parsedTheme = _parseThemeMode(rawTheme);
      final normalizedCurrency = rawCurrency?.trim().toUpperCase() ?? '';
      final resolvedCurrency = _isoCurrencyRegex.hasMatch(normalizedCurrency)
          ? normalizedCurrency
          : 'USD';

      final resolvedHideWidget = rawHideWidget == 'true';
      final resolvedHandle = rawPaymentHandle?.trim() ?? '';
      final resolvedRecurring = rawRecurring != null
          ? rawRecurring == 'true'
          : (recurringPref?.enabled ?? false);
      final resolvedDigest = rawDigest != null
          ? rawDigest == 'true'
          : (digestPref?.enabled ?? false);
      final parsedCadence = rawCadence != null
          ? int.tryParse(rawCadence)
          : digestPref?.cadenceDays;
      final resolvedCadence = (parsedCadence ?? 7).clamp(1, 365);

      if (!mounted) return;
      state = state.copyWith(
        themeMode: parsedTheme,
        defaultCurrency: resolvedCurrency,
        displayName: rawDisplayName?.trim() ?? '',
        hideWidgetAmounts: resolvedHideWidget,
        paymentHandle: resolvedHandle,
        recurringRemindersEnabled: resolvedRecurring,
        balanceDigestEnabled: resolvedDigest,
        balanceDigestCadenceDays: resolvedCadence,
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

  Future<void> setHideWidgetAmounts(bool hide) async {
    await _db.setSetting(hideWidgetAmountsKey, hide ? 'true' : 'false');
    if (!mounted) return;
    state = state.copyWith(hideWidgetAmounts: hide);
  }

  Future<void> setPaymentHandle(String handle) async {
    final normalized =
        PaymentLinkBuilder.validateAndNormalizePaymentHandle(handle);
    await _db.setSetting(paymentHandleKey, normalized);
    if (!mounted) return;
    state = state.copyWith(paymentHandle: normalized);
  }

  Future<void> setRecurringRemindersEnabled(bool enabled) async {
    await _db.setSetting(
      recurringRemindersEnabledKey,
      enabled ? 'true' : 'false',
    );
    final existing =
        await _getReminderPrefSafe(ReminderService.recurringPrefId);
    await _upsertReminderPrefSafe(
      ReminderPrefRecord(
        id: ReminderService.recurringPrefId,
        type: 'recurring',
        enabled: enabled,
        cadenceDays: 1,
        lastNotifiedMillis: existing?.lastNotifiedMillis,
      ),
    );
    if (!mounted) return;
    state = state.copyWith(recurringRemindersEnabled: enabled);
  }

  Future<void> setBalanceDigestEnabled(bool enabled) async {
    await _db.setSetting(
      balanceDigestEnabledKey,
      enabled ? 'true' : 'false',
    );
    final existing =
        await _getReminderPrefSafe(ReminderService.balanceDigestPrefId);
    await _upsertReminderPrefSafe(
      ReminderPrefRecord(
        id: ReminderService.balanceDigestPrefId,
        type: 'balance_digest',
        enabled: enabled,
        cadenceDays: state.balanceDigestCadenceDays,
        lastNotifiedMillis: existing?.lastNotifiedMillis,
      ),
    );
    if (!mounted) return;
    state = state.copyWith(balanceDigestEnabled: enabled);
  }

  Future<void> setBalanceDigestCadenceDays(int days) async {
    if (days < 1 || days > 365) {
      throw FormatException(
        'Balance digest cadence must be between 1 and 365 days: $days',
      );
    }
    await _db.setSetting(balanceDigestCadenceDaysKey, days.toString());
    final existing =
        await _getReminderPrefSafe(ReminderService.balanceDigestPrefId);
    await _upsertReminderPrefSafe(
      ReminderPrefRecord(
        id: ReminderService.balanceDigestPrefId,
        type: 'balance_digest',
        enabled: state.balanceDigestEnabled,
        cadenceDays: days,
        lastNotifiedMillis: existing?.lastNotifiedMillis,
      ),
    );
    if (!mounted) return;
    state = state.copyWith(balanceDigestCadenceDays: days);
  }

  Future<ReminderPrefRecord?> _getReminderPrefSafe(String id) async {
    try {
      return await _db.getReminderPref(id);
    } catch (_) {
      return null;
    }
  }

  Future<void> _upsertReminderPrefSafe(ReminderPrefRecord pref) async {
    try {
      await _db.upsertReminderPref(pref);
    } catch (_) {
      // Minimal test schemas may omit reminder_prefs; app_settings remains authoritative.
    }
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
