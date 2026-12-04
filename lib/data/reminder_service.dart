import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../domain/debt_simplifier.dart';
import '../domain/models.dart';
import 'local_database.dart';
import 'recurring_expense_engine.dart';

/// Platform abstraction over local OS notifications (`flutter_local_notifications`),
/// enabling deterministic headless tests without platform channels.
abstract interface class LocalNotificationAdapter {
  Future<void> initialize();

  Future<bool> ensurePermission();

  Future<void> show({
    required int id,
    required String title,
    required String body,
    String? payload,
  });

  Future<void> scheduleWeekly({
    required int id,
    required String title,
    required String body,
    String? payload,
  });

  Future<void> cancel(int id);
}

class _FlutterLocalNotificationAdapter implements LocalNotificationAdapter {
  _FlutterLocalNotificationAdapter({FlutterLocalNotificationsPlugin? plugin})
      : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  static const String _channelId = 'fairledger_reminders';
  static const String _channelName = 'FairLedger Reminders';
  static const String _channelDescription =
      'Local reminders for due recurring bills and unsettled balances';

  final FlutterLocalNotificationsPlugin _plugin;
  bool _initialized = false;

  static const NotificationDetails _defaultDetails = NotificationDetails(
    android: AndroidNotificationDetails(
      _channelId,
      _channelName,
      channelDescription: _channelDescription,
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
    ),
    iOS: DarwinNotificationDetails(),
    macOS: DarwinNotificationDetails(),
  );

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    const initSettings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
      macOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    );
    await _plugin.initialize(initSettings);
    _initialized = true;
  }

  @override
  Future<bool> ensurePermission() async {
    try {
      await initialize();

      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      if (android != null) {
        final granted = await android.requestNotificationsPermission();
        if (granted == false) return false;
      }

      final ios = _plugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>();
      if (ios != null) {
        final granted = await ios.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        return granted ?? false;
      }

      final macos = _plugin.resolvePlatformSpecificImplementation<
          MacOSFlutterLocalNotificationsPlugin>();
      if (macos != null) {
        final granted = await macos.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        return granted ?? false;
      }

      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on UnimplementedError {
      return false;
    } on UnsupportedError {
      return false;
    }
  }

  @override
  Future<void> show({
    required int id,
    required String title,
    required String body,
    String? payload,
  }) async {
    await initialize();
    await _plugin.show(
      id,
      title,
      body,
      _defaultDetails,
      payload: payload,
    );
  }

  @override
  Future<void> scheduleWeekly({
    required int id,
    required String title,
    required String body,
    String? payload,
  }) async {
    await initialize();
    await _plugin.periodicallyShow(
      id,
      title,
      body,
      RepeatInterval.weekly,
      _defaultDetails,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: payload,
    );
  }

  @override
  Future<void> cancel(int id) async {
    await initialize();
    await _plugin.cancel(id);
  }
}

/// Recorded notification call for [InMemoryLocalNotificationAdapter].
class RecordedLocalNotification {
  const RecordedLocalNotification({
    required this.id,
    required this.title,
    required this.body,
    this.payload,
    this.isPeriodic = false,
  });

  final int id;
  final String title;
  final String body;
  final String? payload;
  final bool isPeriodic;
}

/// Pure-Dart in-memory [LocalNotificationAdapter] for headless unit and widget tests.
class InMemoryLocalNotificationAdapter implements LocalNotificationAdapter {
  InMemoryLocalNotificationAdapter({this.permissionGranted = true});

  bool permissionGranted;
  bool initialized = false;
  int ensurePermissionCalls = 0;

  final Map<int, RecordedLocalNotification> shownNotifications = {};
  final Map<int, RecordedLocalNotification> scheduledWeeklyNotifications = {};
  final List<int> cancelledIds = [];

  @override
  Future<void> initialize() async {
    initialized = true;
  }

  @override
  Future<bool> ensurePermission() async {
    ensurePermissionCalls += 1;
    await initialize();
    return permissionGranted;
  }

  @override
  Future<void> show({
    required int id,
    required String title,
    required String body,
    String? payload,
  }) async {
    await initialize();
    shownNotifications[id] = RecordedLocalNotification(
      id: id,
      title: title,
      body: body,
      payload: payload,
      isPeriodic: false,
    );
  }

  @override
  Future<void> scheduleWeekly({
    required int id,
    required String title,
    required String body,
    String? payload,
  }) async {
    await initialize();
    scheduledWeeklyNotifications[id] = RecordedLocalNotification(
      id: id,
      title: title,
      body: body,
      payload: payload,
      isPeriodic: true,
    );
  }

  @override
  Future<void> cancel(int id) async {
    shownNotifications.remove(id);
    scheduledWeeklyNotifications.remove(id);
    cancelledIds.add(id);
  }
}

/// Summary returned by [ReminderService.syncPreferencesAndSchedule].
class ReminderSyncStatus {
  const ReminderSyncStatus({
    required this.permissionGranted,
    required this.recurringEnabled,
    required this.balanceDigestEnabled,
    required this.dueRecurringCount,
    required this.unsettledGroupCount,
    required this.recurringNotified,
    required this.balanceDigestNotified,
  });

  final bool permissionGranted;
  final bool recurringEnabled;
  final bool balanceDigestEnabled;
  final int dueRecurringCount;
  final int unsettledGroupCount;
  final bool recurringNotified;
  final bool balanceDigestNotified;
}

/// Offline-only local reminder scheduler backed by SQLite `reminder_prefs`
/// (`FEAT-P3-02`, `CORE-502`).
class ReminderService {
  ReminderService({
    required LocalDatabase localDb,
    LocalNotificationAdapter? adapter,
  })  : _localDb = localDb,
        _adapter = adapter ?? _FlutterLocalNotificationAdapter();

  static const String recurringPrefId = 'recurring';
  static const String balanceDigestPrefId = 'balance_digest';

  static const int recurringNotificationId = 5001;
  static const int balanceDigestNotificationId = 5002;

  static const int upcomingRecurringWindowMillis = Duration.millisecondsPerDay;

  final LocalDatabase _localDb;
  final LocalNotificationAdapter _adapter;

  /// Persists reminder preferences in SQLite `reminder_prefs` and schedules or
  /// cancels local notifications cleanly without central push servers.
  Future<ReminderSyncStatus> syncPreferencesAndSchedule({
    required bool recurringEnabled,
    required bool balanceDigestEnabled,
    required int digestCadenceDays,
    required List<RecurringRule> recurringRules,
    required List<ExpenseGroup> groups,
    required List<Expense> expenses,
    required List<Settlement> settlements,
    required String activeUserId,
    int? nowMillis,
  }) async {
    final effectiveNow =
        nowMillis ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final normalizedCadenceDays = digestCadenceDays.clamp(1, 365);

    final existingRecurring =
        await _localDb.getReminderPref(recurringPrefId);
    final existingDigest =
        await _localDb.getReminderPref(balanceDigestPrefId);

    final dueRules = _findUpcomingOrDueRules(
      recurringRules: recurringRules,
      nowMillis: effectiveNow,
    );
    final unsettledGroupCount = _countUnsettledNegativeGroups(
      groups: groups,
      expenses: expenses,
      settlements: settlements,
      activeUserId: activeUserId,
    );

    await _localDb.upsertReminderPref(
      ReminderPrefRecord(
        id: recurringPrefId,
        type: 'recurring',
        enabled: recurringEnabled,
        cadenceDays: 1,
        lastNotifiedMillis: existingRecurring?.lastNotifiedMillis,
      ),
    );
    await _localDb.upsertReminderPref(
      ReminderPrefRecord(
        id: balanceDigestPrefId,
        type: 'balance_digest',
        enabled: balanceDigestEnabled,
        cadenceDays: normalizedCadenceDays,
        lastNotifiedMillis: existingDigest?.lastNotifiedMillis,
      ),
    );

    if (!recurringEnabled && !balanceDigestEnabled) {
      if (existingRecurring?.enabled == true) {
        await _cancelSafe(recurringNotificationId);
      }
      if (existingDigest?.enabled == true) {
        await _cancelSafe(balanceDigestNotificationId);
      }
      return ReminderSyncStatus(
        permissionGranted: true,
        recurringEnabled: false,
        balanceDigestEnabled: false,
        dueRecurringCount: dueRules.length,
        unsettledGroupCount: unsettledGroupCount,
        recurringNotified: false,
        balanceDigestNotified: false,
      );
    }

    final granted = await _adapter.ensurePermission();
    if (!granted) {
      await _cancelSafe(recurringNotificationId);
      await _cancelSafe(balanceDigestNotificationId);
      return ReminderSyncStatus(
        permissionGranted: false,
        recurringEnabled: recurringEnabled,
        balanceDigestEnabled: balanceDigestEnabled,
        dueRecurringCount: dueRules.length,
        unsettledGroupCount: unsettledGroupCount,
        recurringNotified: false,
        balanceDigestNotified: false,
      );
    }

    var recurringNotified = false;
    if (!recurringEnabled || dueRules.isEmpty) {
      await _cancelSafe(recurringNotificationId);
    } else {
      final lastRecurring = existingRecurring?.lastNotifiedMillis;
      final dueCooldownElapsed = lastRecurring == null ||
          (effectiveNow - lastRecurring) >= Duration.millisecondsPerDay;
      if (dueCooldownElapsed) {
        final body = dueRules.length == 1
            ? '${dueRules.first.template.title} is due soon'
            : '${dueRules.length} recurring expenses are due soon';
        final shown = await _runSafe(
          () => _adapter.show(
            id: recurringNotificationId,
            title: 'Upcoming Recurring Bills',
            body: body,
            payload: 'fairledger://recurring',
          ),
        );
        if (shown) {
          recurringNotified = true;
          await _localDb.upsertReminderPref(
            ReminderPrefRecord(
              id: recurringPrefId,
              type: 'recurring',
              enabled: true,
              cadenceDays: 1,
              lastNotifiedMillis: effectiveNow,
            ),
          );
        }
      }
    }

    var balanceDigestNotified = false;
    if (!balanceDigestEnabled || unsettledGroupCount <= 0) {
      await _cancelSafe(balanceDigestNotificationId);
    } else {
      final digestBody =
          'You have unsettled balances in $unsettledGroupCount groups';

      await _runSafe(
        () => _adapter.scheduleWeekly(
          id: balanceDigestNotificationId,
          title: 'FairLedger Balance Summary',
          body: digestBody,
          payload: 'fairledger://balances',
        ),
      );

      final lastDigest = existingDigest?.lastNotifiedMillis;
      final cadenceMillis =
          normalizedCadenceDays * Duration.millisecondsPerDay;
      final cadenceElapsed =
          lastDigest == null || (effectiveNow - lastDigest) >= cadenceMillis;
      if (cadenceElapsed) {
        final shown = await _runSafe(
          () => _adapter.show(
            id: balanceDigestNotificationId,
            title: 'FairLedger Balance Summary',
            body: digestBody,
            payload: 'fairledger://balances',
          ),
        );
        if (shown) {
          balanceDigestNotified = true;
          await _localDb.upsertReminderPref(
            ReminderPrefRecord(
              id: balanceDigestPrefId,
              type: 'balance_digest',
              enabled: true,
              cadenceDays: normalizedCadenceDays,
              lastNotifiedMillis: effectiveNow,
            ),
          );
        }
      }
    }

    return ReminderSyncStatus(
      permissionGranted: true,
      recurringEnabled: recurringEnabled,
      balanceDigestEnabled: balanceDigestEnabled,
      dueRecurringCount: dueRules.length,
      unsettledGroupCount: unsettledGroupCount,
      recurringNotified: recurringNotified,
      balanceDigestNotified: balanceDigestNotified,
    );
  }

  static List<RecurringRule> _findUpcomingOrDueRules({
    required List<RecurringRule> recurringRules,
    required int nowMillis,
  }) {
    final horizon = nowMillis + upcomingRecurringWindowMillis;
    return recurringRules
        .where(
          (r) =>
              !r.isDeleted &&
              !r.isPaused &&
              r.nextDueMillis <= horizon &&
              (r.endMillis == null || r.nextDueMillis <= r.endMillis!),
        )
        .toList();
  }

  static int _countUnsettledNegativeGroups({
    required List<ExpenseGroup> groups,
    required List<Expense> expenses,
    required List<Settlement> settlements,
    required String activeUserId,
  }) {
    final normalizedUser = activeUserId.trim().toLowerCase();
    if (normalizedUser.isEmpty) return 0;

    final expensesByGroup = <String, List<Expense>>{};
    for (final exp in expenses) {
      if (!exp.isDeleted) {
        expensesByGroup.putIfAbsent(exp.groupId, () => []).add(exp);
      }
    }

    final settlementsByGroup = <String, List<Settlement>>{};
    for (final s in settlements) {
      if (!s.isDeleted) {
        settlementsByGroup.putIfAbsent(s.groupId, () => []).add(s);
      }
    }

    final groupIds = <String>{
      for (final g in groups) g.id,
      ...expensesByGroup.keys,
      ...settlementsByGroup.keys,
    };

    var count = 0;
    for (final groupId in groupIds) {
      final balancesByCurrency = DebtSimplifier.computeNetBalances(
        expenses: expensesByGroup[groupId] ?? const [],
        settlements: settlementsByGroup[groupId] ?? const [],
      );
      var hasNegativeBalance = false;
      for (final userBalances in balancesByCurrency.values) {
        var netForUser = 0;
        for (final entry in userBalances.entries) {
          if (entry.key.trim().toLowerCase() == normalizedUser) {
            netForUser += entry.value;
          }
        }
        if (netForUser < 0) {
          hasNegativeBalance = true;
          break;
        }
      }
      if (hasNegativeBalance) {
        count += 1;
      }
    }
    return count;
  }

  Future<void> _cancelSafe(int id) async {
    await _runSafe(() => _adapter.cancel(id));
  }

  Future<bool> _runSafe(Future<void> Function() action) async {
    try {
      await action();
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on UnimplementedError {
      return false;
    } on UnsupportedError {
      return false;
    }
  }
}
