import AppIntents
import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
    var date = Date()
    let catalog: Catalog?
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { entry() }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(entry())
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [entry()], policy: .after(Date().addingTimeInterval(900))))
    }
    private func entry() -> Entry { Entry(catalog: try? Catalog.read()) }
}

struct NodesView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry
    private let launcher = URL(string: "\(Node.launchScheme)://list")!

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let catalog = entry.catalog, !catalog.nodes.isEmpty {
                let page = catalog.currentWidgetPage
                let nodes = catalog.widgetPage(page, in: catalog.widgetNodes)
                let grid: WidgetGrid = family == .systemLarge ? .large : (family == .systemExtraLarge ? .extraLarge : .medium)
                let columns = grid.columns
                if family != .systemMedium || catalog.pages > 1 {
                    HStack {
                        Link("All Computers", destination: launcher)
                            .font(.headline)
                        Spacer()
                        if catalog.pages > 1 {
                            Link(destination: URL(string: "\(Node.launchScheme)://page/\((page + 1) % catalog.pages)")!) {
                                Text("\(page + 1)/\(catalog.pages)  ›").font(.caption.bold())
                            }.accessibilityLabel("Next page")
                        }
                    }
                }
                ForEach(0..<((nodes.count + columns - 1) / columns), id: \.self) { row in
                    HStack(spacing: 3) {
                        ForEach(0..<columns, id: \.self) { col in
                            let index = row * columns + col
                            if index < nodes.count {
                                let node = nodes[index]
                                Link(destination: node.launchURL) {
                                    VStack(spacing: 2) {
                                        NodeIcon(node: node, side: grid.portrait)
                                        Text(verbatim: node.displayName)
                                            .font(.system(size: family == .systemMedium ? 11 : 12, weight: .medium))
                                            .lineLimit(1).minimumScaleFactor(0.72)
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .contentShape(Rectangle())
                                }.accessibilityLabel(node.primaryAction.rawValue + " on " + node.displayName)
                            } else {
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            } else {
                Link(entry.catalog == nil ? "Open Remote Nodes to load computers" : "All Computers is empty",
                     destination: launcher).font(.headline)
            }
        }
        .widgetURL(launcher)
        .containerBackground(.background, for: .widget)
    }
}

struct RemoteNodesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RemoteNodes", provider: Provider()) { entry in
            NodesView(entry: entry)
        }
        .configurationDisplayName("Remote Nodes Direct")
        .description("Open saved computers. Choose their order in All Computers under Organize → Widget Layout.")
        .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLarge])
    }
}

struct ComputerEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Computer"
    static var defaultQuery = ComputerQuery()
    let id: UUID
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}
struct ComputerQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [ComputerEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }
    func suggestedEntities() async throws -> [ComputerEntity] {
        do { return try Catalog.read().nodes.map { ComputerEntity(id: $0.id, name: $0.displayName) } }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { return [] }
    }
}
struct FavoriteIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Choose Computer"
    @Parameter(title: "Computer") var computer: ComputerEntity?
}
struct FavoriteEntry: TimelineEntry { let date = Date(); let node: Node? }
struct FavoriteProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> FavoriteEntry { FavoriteEntry(node: (try? Catalog.read())?.nodes.first) }
    func snapshot(for configuration: FavoriteIntent, in context: Context) async -> FavoriteEntry { entry(configuration) }
    func timeline(for configuration: FavoriteIntent, in context: Context) async -> Timeline<FavoriteEntry> {
        Timeline(entries: [entry(configuration)], policy: .after(Date().addingTimeInterval(900)))
    }
    private func entry(_ config: FavoriteIntent) -> FavoriteEntry {
        let nodes = (try? Catalog.read())?.nodes ?? []
        return FavoriteEntry(node: config.computer.map { selected in nodes.first { $0.id == selected.id } } ?? nodes.first)
    }
}
struct FavoriteWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "RemoteNodesFavorite", intent: FavoriteIntent.self, provider: FavoriteProvider()) { entry in
            VStack(spacing: 6) {
                if let node = entry.node {
                    NodeIcon(node: node,side: 88)
                    Text(node.displayName).font(.caption.bold()).lineLimit(1)
                } else { Text("Choose Computer").font(.headline) }
            }
            .frame(maxWidth: .infinity,maxHeight: .infinity)
            .widgetURL(entry.node?.launchURL ?? URL(string: "\(Node.launchScheme)://list"))
            .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Remote Node")
        .description("Open one computer from its portrait.")
        .supportedFamilies([.systemSmall])
    }
}
@main struct RemoteNodesWidgets: WidgetBundle {
    var body: some Widget { RemoteNodesWidget(); FavoriteWidget() }
}
