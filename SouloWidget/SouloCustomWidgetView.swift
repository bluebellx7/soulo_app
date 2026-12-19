import SwiftUI
import WidgetKit

struct SouloCustomWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SouloCustomWidgetConfiguration.kind, provider: CustomWidgetProvider()) { entry in
            CustomWidgetEntryView(entry: entry)
                .widgetURL(entry.configuration.widgetURL)
        }
        .configurationDisplayName(Text("widget_gallery_title", tableName: "Customization"))
        .description(Text("widget_gallery_description", tableName: "Customization"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct CustomWidgetEntry: TimelineEntry {
    let date = Date.now
    let configuration: SouloCustomWidgetConfiguration
    let wallpaper: UIImage?
    var feedValue: String?
}

private struct CustomWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> CustomWidgetEntry {
        CustomWidgetEntry(configuration: .standard, wallpaper: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (CustomWidgetEntry) -> Void) {
        completion(currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CustomWidgetEntry>) -> Void) {
        let initial = currentEntry()
        guard let feed = initial.configuration.feed else {
            completion(Timeline(entries: [initial], policy: .never))
            return
        }
        Task {
            var entry = initial
            entry.feedValue = try? await feed.fetch()
            let interval = entry.feedValue == nil ? min(feed.refreshInterval, 60 * 60) : feed.refreshInterval
            completion(Timeline(entries: [entry], policy: .after(Date.now.addingTimeInterval(interval))))
        }
    }

    private func currentEntry() -> CustomWidgetEntry {
        let configuration = SouloCustomWidgetConfiguration.load() ?? .standard
        let wallpaper = configuration.palette == .wallpaper ? SouloWidgetWallpaper.load().flatMap(UIImage.init(data:)) : nil
        return CustomWidgetEntry(configuration: configuration, wallpaper: wallpaper)
    }
}

private struct CustomWidgetEntryView: View {
    let entry: CustomWidgetEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let content = SouloCustomWidgetContent(configuration: entry.configuration, isWide: family != .systemSmall,
                                               feedValue: entry.feedValue, linksEnabled: true, isLarge: family == .systemLarge)
        let background = SouloCustomWidgetBackground(palette: entry.configuration.palette, wallpaper: entry.wallpaper,
            customColor: SouloCustomWidgetConfiguration.Colors.color(entry.configuration.colors?.background))
        if #available(iOSApplicationExtension 17.0, *) {
            content.containerBackground(for: .widget) { background }
        } else {
            content.padding(16).background { background }
        }
    }
}
