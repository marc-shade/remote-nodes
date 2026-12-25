import Foundation

extension WidgetLayout {
    /// Positions are absolute across all pages. Only the editor draft changes.
    mutating func move(_ id: UUID, to index: Int) {
        guard mode == .custom, customOrder.indices.contains(index),
              let from = customOrder.firstIndex(of: id), index != from else { return }
        customOrder.remove(at: from)
        customOrder.insert(id, at: index)
    }

    mutating func move(_ id: UUID, to destination: ComputerArrangement.Destination) {
        guard let from = customOrder.firstIndex(of: id) else { return }
        switch destination {
        case .before(let anchor), .after(let anchor):
            guard id != anchor, let position = customOrder.firstIndex(of: anchor) else { return }
            let offset = destination == .after(anchor) ? 1 : 0
            move(id, to: position + offset - (from < position ? 1 : 0))
        case .end: return // A category header is never a widget destination.
        }
    }
}

extension ComputerArrangement {
    /// A move is committed once at drop. Filtered-out cards retain their
    /// relative order. A drop on a removed card or category does nothing.
    mutating func move(_ id: UUID, to destination: Destination, nodes: [Node]) {
        guard let source = nodes.first(where: { $0.id == id }), let from = order.firstIndex(of: id) else { return }
        var remaining = order
        remaining.remove(at: from)
        let target: String?
        let index: Int
        switch destination {
        case .before(let anchor), .after(let anchor):
            guard let node = nodes.first(where: { $0.id == anchor }),
                  let position = remaining.firstIndex(of: anchor) else { return }
            target = grouped ? categoryID(for: node) : nil
            index = position + (destination == .after(anchor) ? 1 : 0)
        case .end(let category):
            guard categories.contains(where: { $0.id == category }) else { return }
            target = category
            let members = Set(nodes.filter { categoryID(for: $0) == category }.map(\.id))
            index = remaining.lastIndex(where: { members.contains($0) }).map { $0 + 1 } ?? remaining.endIndex
        }
        if let target, target != categoryID(for: source) {
            assignments[id.uuidString] = target == source.nodeSystem.rawValue ? nil : target
        }
        remaining.insert(id, at: index)
        order = remaining
    }

    func validatedName(_ input: String, except id: String? = nil) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 60, name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw LauncherError("Enter a category name of 1 to 60 characters on one line.")
        }
        let key = name.folding(options: [.caseInsensitive, .widthInsensitive], locale: .current)
        guard !categories.contains(where: {
            $0.id != id && $0.name.folding(options: [.caseInsensitive, .widthInsensitive], locale: .current) == key
        }) else { throw LauncherError("That category name is already in use.") }
        return name
    }

    @discardableResult
    mutating func addCategory(_ input: String) throws -> String {
        let name = try validatedName(input)
        let category = Category(id: UUID().uuidString, name: name)
        categories.append(category)
        grouped = true
        return category.id
    }

    mutating func rename(_ id: String, to input: String) throws {
        guard let index = categories.firstIndex(where: { $0.id == id && $0.system == nil }) else {
            throw LauncherError("That category is no longer editable.")
        }
        let name = try validatedName(input, except: id)
        categories[index].name = name
    }

    mutating func removeCategory(_ id: String) {
        guard let index = categories.firstIndex(where: { $0.id == id && $0.system == nil }) else { return }
        categories.remove(at: index)
        assignments = assignments.filter { $0.value != id }
    }

    mutating func moveCategory(_ id: String, before anchor: String, after: Bool = false) {
        guard id != anchor, let current = categories.firstIndex(where: { $0.id == id }),
              categories.contains(where: { $0.id == anchor }) else { return }
        let item = categories.remove(at: current)
        if let index = categories.firstIndex(where: { $0.id == anchor }) {
            categories.insert(item, at: index + (after ? 1 : 0))
        }
    }
}
