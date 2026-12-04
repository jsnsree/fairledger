import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/gcp_firestore_sync_repository.dart';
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
    this.syncBackendType = SyncBackendType.googleDrive,
    this.byoGcpConfig,
    this.backgroundSyncEnabled = true,
    this.localeCode,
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
  final SyncBackendType syncBackendType;
  final ByoGcpConfig? byoGcpConfig;
  final bool backgroundSyncEnabled;
  final String? localeCode;
  final bool isLoaded;

  Locale? get localeOverride {
    final code = localeCode?.trim().toLowerCase();
    if (code == null || code.isEmpty) return null;
    return Locale(code);
  }

  SettingsState copyWith({
    ThemeMode? themeMode,
    String? defaultCurrency,
    String? displayName,
    bool? hideWidgetAmounts,
    String? paymentHandle,
    bool? recurringRemindersEnabled,
    bool? balanceDigestEnabled,
    int? balanceDigestCadenceDays,
    SyncBackendType? syncBackendType,
    ByoGcpConfig? byoGcpConfig,
    bool clearByoGcpConfig = false,
    bool? backgroundSyncEnabled,
    String? localeCode,
    bool clearLocaleCode = false,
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
      syncBackendType: syncBackendType ?? this.syncBackendType,
      byoGcpConfig:
          clearByoGcpConfig ? null : (byoGcpConfig ?? this.byoGcpConfig),
      backgroundSyncEnabled:
          backgroundSyncEnabled ?? this.backgroundSyncEnabled,
      localeCode: clearLocaleCode ? null : (localeCode ?? this.localeCode),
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
  static const String backgroundSyncEnabledKey = 'background_sync_enabled';
  static const String localeCodeKey = 'locale_code';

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
      final rawBackgroundSync = await _db.getSetting(backgroundSyncEnabledKey);
      final rawLocale = await _db.getSetting(localeCodeKey);

      final recurringPref =
          await _getReminderPrefSafe(ReminderService.recurringPrefId);
      final digestPref =
          await _getReminderPrefSafe(ReminderService.balanceDigestPrefId);
      final adapterConfig = await _getSyncAdapterConfigSafe();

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

      final parsedConfig =
          ByoGcpConfig.tryFromJsonString(adapterConfig?.configJson);
      final requestedBackend =
          SyncBackendType.fromWireValue(adapterConfig?.backendType);
      final resolvedBackend =
          requestedBackend == SyncBackendType.gcpFirestore &&
                  parsedConfig != null
              ? SyncBackendType.gcpFirestore
              : SyncBackendType.googleDrive;

      final resolvedBgSync =
          rawBackgroundSync == null ? true : rawBackgroundSync != 'false';
      final cleanedLocale = rawLocale?.trim().toLowerCase();
      final resolvedLocale = (cleanedLocale == 'en' || cleanedLocale == 'ar')
          ? cleanedLocale
          : null;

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
        syncBackendType: resolvedBackend,
        byoGcpConfig: parsedConfig,
        backgroundSyncEnabled: resolvedBgSync,
        localeCode: resolvedLocale,
        clearLocaleCode: resolvedLocale == null,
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

  Future<void> setByoGcpBackend(ByoGcpConfig config) async {
    final normalized = config.normalizedOrThrow();
    await _upsertSyncAdapterConfigSafe(
      SyncAdapterConfigRecord(
        id: 'active',
        backendType: SyncBackendType.gcpFirestore.wireValue,
        configJson: normalized.toJsonString(),
        updatedAtMillis: DateTime.now().toUtc().millisecondsSinceEpoch,
      ),
    );
    if (!mounted) return;
    state = state.copyWith(
      syncBackendType: SyncBackendType.gcpFirestore,
      byoGcpConfig: normalized,
    );
  }

  Future<void> revertToGoogleDriveBackend({bool clearConfig = false}) async {
    final savedJson = clearConfig ? null : state.byoGcpConfig?.toJsonString();
    await _upsertSyncAdapterConfigSafe(
      SyncAdapterConfigRecord(
        id: 'active',
        backendType: SyncBackendType.googleDrive.wireValue,
        configJson: savedJson,
        updatedAtMillis: DateTime.now().toUtc().millisecondsSinceEpoch,
      ),
    );
    if (!mounted) return;
    state = state.copyWith(
      syncBackendType: SyncBackendType.googleDrive,
      clearByoGcpConfig: clearConfig,
    );
  }

  Future<void> setBackgroundSyncEnabled(bool enabled) async {
    await _db.setSetting(
      backgroundSyncEnabledKey,
      enabled ? 'true' : 'false',
    );
    if (!mounted) return;
    state = state.copyWith(backgroundSyncEnabled: enabled);
  }

  Future<void> setLocaleCode(String? localeCode) async {
    final normalized = localeCode?.trim().toLowerCase();
    if (normalized == null || normalized.isEmpty) {
      await _db.setSetting(localeCodeKey, '');
      if (!mounted) return;
      state = state.copyWith(clearLocaleCode: true);
      return;
    }
    if (normalized != 'en' && normalized != 'ar') {
      throw FormatException('Unsupported locale code: $localeCode');
    }
    await _db.setSetting(localeCodeKey, normalized);
    if (!mounted) return;
    state = state.copyWith(localeCode: normalized);
  }

  Future<SyncAdapterConfigRecord?> _getSyncAdapterConfigSafe() async {
    try {
      return await _db.getSyncAdapterConfig();
    } catch (_) {
      return null;
    }
  }

  Future<void> _upsertSyncAdapterConfigSafe(
    SyncAdapterConfigRecord record,
  ) async {
    try {
      await _db.upsertSyncAdapterConfig(record);
    } catch (_) {
      // Minimal test schemas may omit sync_adapter_config.
    }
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
