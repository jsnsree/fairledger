import '../data/local_database.dart';
import '../domain/models.dart';
import '../state/ledger_providers.dart';

/// Shared UI helper for resolving raw user IDs/emails to friendly display names
/// without exposing internal `'local_me'` identifiers in user-facing labels.
class DisplayNameHelper {
  const DisplayNameHelper._();

  /// Resolves [userId] to `"You"` for the active user, `"You (Offline)"` for an
  /// unmerged `'local_me'` ID while signed in, a cached [AppUser.displayName],
  /// or a friendly fallback derived from the email/identifier.
  static String resolve(
    String userId, {
    required String activeUserId,
    List<AppUser> users = const [],
  }) {
    final trimmed = userId.trim();
    if (trimmed.isEmpty) return 'Member';

    final normalized = trimmed.toLowerCase();
    final normalizedActive = activeUserId.trim().toLowerCase();

    if (normalized == LocalDatabase.localFallbackUserId) {
      return normalizedActive == LocalDatabase.localFallbackUserId
          ? 'You'
          : 'You (Offline)';
    }

    if (normalized == normalizedActive) {
      return 'You';
    }

    for (final user in users) {
      if (user.id.trim().toLowerCase() == normalized ||
          user.email.trim().toLowerCase() == normalized) {
        final name = user.displayName.trim();
        if (name.isNotEmpty) return name;
      }
    }

    if (trimmed.contains('@')) {
      final localPart = trimmed.split('@').first.trim();
      if (localPart.isNotEmpty) return localPart;
    }

    return trimmed;
  }

  /// Convenience wrapper reading `activeUserId` and `users` from [state].
  static String resolveFromState(String userId, LedgerState state) {
    return resolve(
      userId,
      activeUserId: state.activeUserId,
      users: state.users,
    );
  }

  /// Safely returns a single uppercase initial for avatar badges without
  /// throwing a [RangeError] on empty strings.
  static String initialOf(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return '?';
    return trimmed[0].toUpperCase();
  }

  /// Basic email format validation matching `LedgerCoordinator`.
  static bool isValidEmail(String email) {
    final trimmed = email.trim();
    if (trimmed.isEmpty || trimmed.contains(' ')) return false;
    final atIdx = trimmed.indexOf('@');
    if (atIdx <= 0 || atIdx == trimmed.length - 1) return false;
    final domain = trimmed.substring(atIdx + 1);
    return domain.contains('.') &&
        !domain.startsWith('.') &&
        !domain.endsWith('.');
  }
}

/// Date-range presets shared across `GroupDetailScreen` and `_ActivityTab`.
enum DateRangePreset {
  all,
  thisMonth,
  lastMonth,
}

class DateFilterHelper {
  const DateFilterHelper._();

  static String label(DateRangePreset preset) {
    switch (preset) {
      case DateRangePreset.all:
        return 'All';
      case DateRangePreset.thisMonth:
        return 'This Month';
      case DateRangePreset.lastMonth:
        return 'Last Month';
    }
  }

  static bool matchesPreset(
    int timestampMillis,
    DateRangePreset preset, {
    DateTime? now,
  }) {
    if (preset == DateRangePreset.all) return true;
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMillis).toLocal();
    final refNow = (now ?? DateTime.now()).toLocal();

    if (preset == DateRangePreset.thisMonth) {
      return dt.year == refNow.year && dt.month == refNow.month;
    }

    final lastMonthYear = refNow.month == 1 ? refNow.year - 1 : refNow.year;
    final lastMonth = refNow.month == 1 ? 12 : refNow.month - 1;
    return dt.year == lastMonthYear && dt.month == lastMonth;
  }

  /// Human-friendly relative timestamp label (e.g., `"Just now"`, `"5m ago"`).
  static String formatRelativeTime(int timestampMillis, {DateTime? now}) {
    final then = DateTime.fromMillisecondsSinceEpoch(timestampMillis);
    final refNow = now ?? DateTime.now();
    final diff = refNow.difference(then);

    if (diff.isNegative || diff.inSeconds < 60) {
      return 'Just now';
    }
    if (diff.inMinutes < 60) {
      return '${diff.inMinutes}m ago';
    }
    if (diff.inHours < 24) {
      return '${diff.inHours}h ago';
    }
    if (diff.inDays < 30) {
      return '${diff.inDays}d ago';
    }
    final months = diff.inDays ~/ 30;
    return '${months}mo ago';
  }
}
