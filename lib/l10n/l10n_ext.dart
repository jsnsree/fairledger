import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import 'generated/app_localizations.dart';

export 'generated/app_localizations.dart';

extension AppLocalizationsX on BuildContext {
  /// Returns active [AppLocalizations] or falls back cleanly to English when
  /// widgets are pumped in isolation without localization delegates.
  AppLocalizations get l10n =>
      AppLocalizations.of(this) ?? lookupAppLocalizations(const Locale('en'));

  /// Locale-aware short date formatting honoring active LTR/RTL locale.
  String formatShortDate(DateTime dateTime) {
    final localeName = Localizations.maybeLocaleOf(this)?.toLanguageTag();
    return DateFormat.yMMMd(localeName).format(dateTime);
  }
}
