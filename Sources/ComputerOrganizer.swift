import SwiftUI
import UniformTypeIdentifiers

struct CategoryEditorRequest: Identifiable {
    let id = UUID()
    var category: ComputerArrangement.Category?
    var computer: UUID?
}

struct CategoryEditor: View {
    @ObservedObject var store: NodeStore
    let request: CategoryEditorRequest
    @State private var name = ""
    @State private var error: String?
    @FocusState private var editing: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(request.category == nil ? "New Category" : "Rename Category",
                  systemImage: request.category == nil ? "folder.badge.plus" : "folder")
                .font(.title2.weight(.semibold))
            TextField("Category name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($editing)
                .onSubmit(commit)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            } else if let id = request.computer, let node = store.catalog.nodes.first(where: { $0.id == id }) {
                Text("Move \(node.displayName) into this category.").foregroundStyle(.secondary)
            } else if request.category == nil {
                Text("Drag computers into this category to organize them.").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(request.category == nil ? "Create Category" : "Save", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(width: 345, alignment: .leading)
        .padding(20)
        .onAppear { name = request.category?.name ?? ""; editing = true }
    }

    private func commit() {
        do {
            var reveal: String?
            try store.changeArrangement { arrangement in
                if let category = request.category {
                    try arrangement.rename(category.id, to: name)
                } else {
                    let id = try arrangement.addCategory(name)
                    if let computer = request.computer {
                        arrangement.move(computer, to: .end(id), nodes: store.catalog.nodes)
                    }
                    reveal = id
                }
            }
            if let reveal {
                store.clearSearch()
                store.revealCategory = reveal
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
            editing = true
        }
    }
}

/// Only an opaque, one-use token goes on the drag pasteboard. No addresses,
/// credentials or serialized computer records leave the launcher.
@MainActor final class ComputerDrag {
    typealias Move = @MainActor (UUID, ComputerArrangement.Destination) -> Void
    #if RN_LOCAL_INSTALL
    static let type = UTType(exportedAs: "com.2acrestudios.remotenodes.local.computer-card", conformingTo: .data)
    #else
    static let type = UTType(exportedAs: "com.2acrestudios.remotenodes.direct.computer-card", conformingTo: .data)
    #endif
    private var pending: (id: UUID, token: Data)?

    func begin(_ id: UUID) -> NSItemProvider {
        let token = Data(UUID().uuidString.utf8)
        pending = (id, token)
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.type.identifier,
                                            visibility: .ownProcess) { completion in
            completion(token, nil)
            return nil
        }
        return provider
    }

    func accepts(_ destination: ComputerArrangement.Destination) -> Bool {
        guard let pending else { return false }
        switch destination {
        case .before(let id), .after(let id): return pending.id != id
        case .end: return true
        }
    }

    func receive(_ info: DropInfo, at target: ComputerArrangement.Destination, move: @escaping Move) -> Bool {
        let items = info.itemProviders(for: [Self.type])
        guard accepts(target), items.count == 1, let item = items.first, let drag = pending else { return false }
        pending = nil
        item.loadDataRepresentation(forTypeIdentifier: Self.type.identifier) { data, error in
            guard error == nil, data == drag.token else { return }
            Task { @MainActor in move(drag.id, target) }
        }
        return true
    }
}

private struct ComputerDrop: DropDelegate {
    let drag: ComputerDrag
    let move: ComputerDrag.Move
    let target: ComputerArrangement.Destination
    let width: CGFloat
    let rightToLeft: Bool
    @Binding var indicator: ComputerArrangement.Destination?

    func validateDrop(info: DropInfo) -> Bool {
        drag.accepts(target) && info.hasItemsConforming(to: [ComputerDrag.type])
    }

    private func destination(_ info: DropInfo) -> ComputerArrangement.Destination {
        guard case let .before(id) = target else { return target }
        return (info.location.x < width / 2) != rightToLeft ? .before(id) : .after(id)
    }

    func dropEntered(info: DropInfo) { indicator = destination(info) }
    func dropExited(info: DropInfo) { indicator = nil }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        let next = destination(info)
        if indicator != next { indicator = next }
        return DropProposal(operation: .move)
    }
    func performDrop(info: DropInfo) -> Bool {
        indicator = nil
        return drag.receive(info, at: destination(info), move: move)
    }
}

struct ComputerDropTarget: ViewModifier {
    let drag: ComputerDrag
    let move: ComputerDrag.Move
    let target: ComputerArrangement.Destination
    var width: CGFloat = 0
    var gap: CGFloat = 0
    @State private var indicator: ComputerArrangement.Destination?
    @Environment(\.layoutDirection) private var direction

    init(drag: ComputerDrag, target: ComputerArrangement.Destination, width: CGFloat, gap: CGFloat,
         move: @escaping ComputerDrag.Move) {
        self.drag = drag
        self.target = target
        self.width = width
        self.gap = gap
        self.move = move
    }

    init(drag: ComputerDrag, store: NodeStore, target: ComputerArrangement.Destination,
         width: CGFloat = 0, gap: CGFloat = 0) {
        self.init(drag: drag, target: target, width: width, gap: gap) { [weak store] id, destination in
            guard let store, store.sheet == nil, store.categoryEditor == nil else { return }
            store.moveCard(id, to: destination)
        }
    }

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, gap / 2)
            .contentShape(Rectangle())
            .onDrop(of: [ComputerDrag.type], delegate: ComputerDrop(
                drag: drag, move: move, target: target, width: width + gap,
                rightToLeft: direction == .rightToLeft, indicator: $indicator))
            .overlay {
                if let indicator {
                    switch indicator {
                    case .before, .after:
                        Capsule().fill(Color.accentColor)
                            .frame(width: 3)
                            .frame(maxWidth: .infinity, alignment: indicator == target ? .leading : .trailing)
                            .allowsHitTesting(false)
                    case .end:
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.accentColor.opacity(0.12))
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                }
            }
            .padding(.horizontal, -gap / 2)
    }
}

struct CategoryHeading: View {
    @ObservedObject var store: NodeStore
    let category: ComputerArrangement.Category
    let count: Int
    let previous: String?
    let next: String?
    let drag: ComputerDrag
    @State private var removing = false

    @ViewBuilder private var actions: some View {
        if category.system == nil {
            Button("Rename Category…", systemImage: "pencil") {
                store.categoryEditor = CategoryEditorRequest(category: category)
            }
        }
        Button("Move Category Earlier", systemImage: "arrow.up") {
            if let previous { store.organize { $0.moveCategory(category.id, before: previous) } }
        }.disabled(previous == nil)
        Button("Move Category Later", systemImage: "arrow.down") {
            if let next { store.organize { $0.moveCategory(category.id, before: next, after: true) } }
        }.disabled(next == nil)
        Divider()
        Button("New Category…", systemImage: "folder.badge.plus") {
            store.categoryEditor = CategoryEditorRequest()
        }
        if category.system == nil {
            Button("Remove Category…", systemImage: "trash", role: .destructive) { removing = true }
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(category.name).font(.headline).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .help(category.name)
            Text(count, format: .number)
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Menu(content: { actions }) {
                Image(systemName: "ellipsis").frame(width: 19, height: 17)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Manage category " + category.name)
            .help("Manage category " + category.name)
        }
        .foregroundStyle(.secondary)
        .contextMenu { actions }
        .modifier(ComputerDropTarget(drag: drag, store: store, target: .end(category.id)))
        .alert("Remove “\(category.name)”?", isPresented: $removing) {
            Button("Remove Category", role: .destructive) {
                store.organize { $0.removeCategory(category.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its computers will return to their operating system groups. Connections and saved logins will stay the same.")
        }
    }
}
