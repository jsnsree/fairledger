import WidgetKit
import SwiftUI

private let fairLedgerAppGroup = "group.dev.fairledger.fairledger"

struct FairLedgerEntry: TimelineEntry {
    let date: Date
    let summaryText: String
    let defaultGroupId: String?
}

struct FairLedgerProvider: TimelineProvider {
    func placeholder(in context: Context) -> FairLedgerEntry {
        FairLedgerEntry(date: Date(), summaryText: "All settled up", defaultGroupId: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (FairLedgerEntry) -> Void) {
        completion(loadEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FairLedgerEntry>) -> Void) {
        let entry = loadEntry()
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date()
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }

    private func loadEntry() -> FairLedgerEntry {
        let defaults = UserDefaults(suiteName: fairLedgerAppGroup)
        let summary = defaults?.string(forKey: "fl_summary_text") ?? "Tap Quick Add to split"
        let groupId = defaults?.string(forKey: "fl_default_group_id")
        return FairLedgerEntry(date: Date(), summaryText: summary, defaultGroupId: groupId)
    }
}

struct FairLedgerWidgetEntryView: View {
    var entry: FairLedgerProvider.Entry

    private var quickAddUrl: URL {
        if let groupId = entry.defaultGroupId,
           !groupId.isEmpty,
           let encoded = groupId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let url = URL(string: "fairledger://quick-add?groupId=\(encoded)") {
            return url
        }
        return URL(string: "fairledger://quick-add")!
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("FairLedger")
                .font(.caption.weight(.bold))
                .foregroundStyle(Color(red: 0.78, green: 0.82, blue: 1.0))

            Text(entry.summaryText)
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(2)

            Spacer(minLength: 0)

            Text("+ Quick Add")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(red: 0.25, green: 0.32, blue: 0.71))
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(red: 0.12, green: 0.14, blue: 0.20))
        .widgetURL(quickAddUrl)
    }
}

@main
struct FairLedgerWidget: Widget {
    let kind: String = "FairLedgerWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: FairLedgerProvider()) { entry in
            FairLedgerWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("FairLedger Quick Add")
        .description("View your privacy-aware net balance and open Quick Add.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
