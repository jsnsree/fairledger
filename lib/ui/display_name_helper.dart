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
