import Foundation

/// A section is a projection of the catalog. Dragging never transfers a Node,
/// just its identifier, so an editor or a fleet refresh cannot be overwritten.
struct ComputerSection: Identifiable {
    let category: ComputerArrangement.Category?
    let nodes: [Node]
    var id: String { category?.id ?? "all" }
}

extension ComputerArrangement {
    enum Destination: Equatable {
        case before(UUID)
        case after(UUID)
        case end(String)
    }

    func categoryID(for node: Node) -> String {
        assignments[node.id.uuidString] ?? node.nodeSystem.rawValue
    }

    /// Apply an older layout to today's membership. A stale or repeated
    /// identifier must never hide a computer or create a second card.
    mutating func reconcile(_ nodes: [Node]) {
        var seen = Set<String>()
        categories = categories.filter { !$0.id.isEmpty && $0.id != "all" && seen.insert($0.id).inserted }
        for system in NodeSystem.allCases where seen.insert(system.rawValue).inserted {
            categories.append(Category(id: system.rawValue, name: system.rawValue))
        }
        let keys = Set(nodes.map { $0.id.uuidString })
        assignments = assignments.filter { keys.contains($0.key) && seen.contains($0.value) }
        var missing = Set(nodes.map(\.id))
        order = order.filter { missing.remove($0) != nil }
        // Before the first move, preserve the existing macOS, then Linux grid.
        for system in NodeSystem.allCases {
            for node in nodes where node.nodeSystem == system && missing.remove(node.id) != nil {
                order.append(node.id)
            }
        }
    }

    func sections(_ nodes: [Node], search: String) -> [ComputerSection] {
        let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let titles = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })
        let visible = order.compactMap { byID[$0] }.filter { node in
            query.isEmpty || [node.displayName, node.endpoint, node.sshEndpoint, node.model,
                              node.nodeSystem.rawValue, titles[categoryID(for: node)] ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
        guard grouped else { return visible.isEmpty ? [] : [ComputerSection(category: nil, nodes: visible)] }
        let byCategory = Dictionary(grouping: visible, by: categoryID)
        return categories.compactMap { category in
            let members = byCategory[category.id] ?? []
            // Empty user categories are real drop targets. Search omits empty rows.
            guard !members.isEmpty || (category.system == nil && query.isEmpty) else { return nil }
            return ComputerSection(category: category, nodes: members)
        }
    }
}

extension Catalog {
    var computerArrangement: ComputerArrangement {
        var result = arrangement ?? ComputerArrangement()
        result.reconcile(nodes)
        return result
    }

    /// Filtering the launcher is transient. Both the editor and widget use
    /// the complete, unfiltered order, including custom category positions.
    var appOrder: [Node] {
        computerArrangement.sections(nodes, search: "").flatMap(\.nodes)
    }

    var resolvedWidgetLayout: WidgetLayout {
        (widgetLayout ?? WidgetLayout(customOrder: [])).reconciled(with: nodes)
    }

    func widgetNodes(for layout: WidgetLayout) -> [Node] {
        guard layout.mode == .custom else { return appOrder }
        let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return layout.reconciled(with: nodes).customOrder.compactMap { byID[$0] }
    }

    var widgetNodes: [Node] {
        guard let widgetLayout else { return appOrder }
        return widgetNodes(for: widgetLayout)
    }

    var currentWidgetPage: Int { min(max(0, page), pages - 1) }

    func widgetPage(_ index: Int, in ordered: [Node]) -> [Node] {
        guard (0..<pages).contains(index) else { return [] }
        return Array(ordered.dropFirst(index * Self.capacity).prefix(Self.capacity))
    }
}

extension WidgetLayout {
    func reconciled(with nodes: [Node]) -> Self {
        var missing = Set(nodes.map(\.id))
        var result = self
        result.customOrder = customOrder.filter { missing.remove($0) != nil }
        for node in nodes where missing.remove(node.id) != nil { result.customOrder.append(node.id) }
        return result
    }
}

/// The editor previews the same row breaks the extension actually uses.
enum WidgetGrid: String, CaseIterable {
    case medium = "Medium"
    case large = "Large"
    case extraLarge = "Extra Large"
    var columns: Int { self == .large ? 2 : 4 }
    var portrait: CGFloat {
        switch self {
        case .medium: return 42
        case .large: return 48
        case .extraLarge: return 88
        }
    }
}
