# iOS WidgetKit Extension Setup (`FEAT-P3-01`)

`FairLedgerWidget.swift` matches `WidgetBridgeService.iosWidgetKind` (`"FairLedgerWidget"`) and reads `fl_summary_text` + `fl_default_group_id` written via App Group `group.dev.fairledger.fairledger`.

To enable the Widget Extension in Xcode on macOS:
1. Open `ios/Runner.xcworkspace`.
2. **Signing & Capabilities** on `Runner`: add **App Groups** (`group.dev.fairledger.fairledger`).
3. **File -> New -> Target -> Widget Extension** (`Product Name`: `FairLedgerWidget`, uncheck Live Activity/Control unless desired), replace its Swift file with `ios/FairLedgerWidget/FairLedgerWidget.swift`, and add the same App Group (`group.dev.fairledger.fairledger`) to the extension target.
4. Confirm Runner's `Info.plist` includes `fairledger` under `CFBundleURLTypes` (already configured).
