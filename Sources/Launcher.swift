import SwiftUI

struct NodeSheet: Identifiable {
    enum Kind { case edit, add, widgetLayout, help, privacy }
    let id = UUID(); let kind: Kind; let node: Node?
}

/// Choose a common tile size for the visible groups, including search results.
/// Measure the viewport outside the scroll view so wrapping cannot resize it.
struct ComputerLayout {
    let inline: Bool
    let inset, gap, sectionGap, tileWidth, portrait: CGFloat
    let capacity: Int
    let compact, tight: Bool
    var horizontalInset: CGFloat { tileWidth < 126 ? 4 : 10 }

    init(size: CGSize, counts: [Int]) {
        let total = counts.reduce(0, +)
        let joins = max(0, counts.count - 1)
        let width = max(1, size.width)
        let height = max(1, size.height)
        // Three 24-point controls and the overflow menu must remain reachable.
        let minimum: CGFloat = 94
        let fits = width >= 20 + CGFloat(total) * (minimum + 6) - 6 + CGFloat(joins) * 12
        inline = joins > 0 && fits && (height < 430 || width >= height * 2.35)
        let desired = max(1, inline ? total : (counts.max() ?? 0))
        let maxColumns = max(1, Int((width - 14) / (minimum + 6)))
        let rows = inline ? 1 : counts.reduce(0) { $0 + (max(1, $1) + maxColumns - 1) / maxColumns }
        let perGroup = height / CGFloat(max(1, rows))
        tight = perGroup < 198
        compact = perGroup < 242
        let narrow = width < 44 + CGFloat(desired) * 138 + CGFloat(inline ? joins : 0) * 16
        inset = narrow || tight ? 10 : compact ? 14 : 22
        gap = narrow ? 6 : 12
        sectionGap = inline ? (narrow ? 18 : 28) : tight ? 8 : compact ? 14 : 24
        let usable = width - 2 * inset - (inline ? CGFloat(joins) * (sectionGap - gap) : 0)
        let fit = max(1, min(desired, Int((usable + gap) / (minimum + gap))))
        // Share the available width between rows instead of leaving a single
        // tiny card in the next row when the window could fit two even rows.
        let wraps = (desired + fit - 1) / fit
        capacity = (desired + wraps - 1) / wraps
        tileWidth = max(minimum, min(256, floor((usable + gap) / CGFloat(capacity) - gap)))
        let preferred: CGFloat = tight ? 42 : compact ? 60 : min(120, floor(perGroup - 164))
        portrait = min(preferred, tileWidth - 46)
    }

    func columns(_ count: Int) -> [GridItem] {
        Array(repeating: GridItem(.fixed(tileWidth), spacing: gap), count: min(count, capacity))
    }
}

struct Launcher: View {
    @ObservedObject var store: NodeStore
    let open: (Node) -> Void
    let desktop: (Node) -> Void
    let terminal: (Node) -> Void
    @State private var removing: Node?
    @State private var drag = ComputerDrag()

    private func fileAction(for node: Node) -> (() -> Void)? {
        return nil
    }

    @ViewBuilder private func menu(for node: Node, in section: ComputerSection,
                                    arrangement: ComputerArrangement) -> some View {
        Button("Edit Computer…", systemImage: "pencil") {
            store.sheet = NodeSheet(kind: .edit, node: node)
        }
        Divider()
        Menu("Move to Category", systemImage: "folder") {
            ForEach(arrangement.categories) { category in
                let here = category.id == arrangement.categoryID(for: node)
                Button {
                    store.moveCard(node.id, to: .end(category.id))
                } label: {
                    if here { Label(category.name, systemImage: "checkmark") }
                    else { Text(category.name) }
                }
                .disabled(here)
            }
            Divider()
            Button("New Category…", systemImage: "folder.badge.plus") {
                store.categoryEditor = CategoryEditorRequest(computer: node.id)
            }
        }
        if let index = section.nodes.firstIndex(where: { $0.id == node.id }) {
            let prev = index > 0 ? section.nodes[index - 1].id : nil
            let next = index + 1 < section.nodes.count ? section.nodes[index + 1].id : nil
            Button("Move Earlier", systemImage: "arrow.left") {
                if let prev { store.moveCard(node.id, to: .before(prev)) }
            }.disabled(prev == nil)
            Button("Move Later", systemImage: "arrow.right") {
                if let next { store.moveCard(node.id, to: .after(next)) }
            }.disabled(next == nil)
        }
        Divider()
        if Vault.canRemember {
            Menu("Forget Saved Login", systemImage: "key") {
                Button("Screen Sharing") {
                    do { try Vault.forget(node) } catch { store.error = error.localizedDescription }
                }
                Button("SSH") {
                    do { try Vault.forget(node, service: .secureShell) } catch { store.error = error.localizedDescription }
                }
            }
        }
        Button("Remove Computer…", systemImage: "trash", role: .destructive) { removing = node }
    }

    private func grid(_ sections: [ComputerSection], arrangement: ComputerArrangement,
                      size: CGSize) -> some View {
        let layout = ComputerLayout(size: size, counts: sections.map { max(1, $0.nodes.count) })
        let stack = layout.inline
            ? AnyLayout(HStackLayout(alignment: .top, spacing: layout.sectionGap))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: layout.sectionGap))
        return ScrollViewReader { reader in
            ScrollView {
                stack {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        let width = layout.inline ? max(1, section.nodes.count) : layout.capacity
                        VStack(alignment: .leading, spacing: layout.tight ? 4 : 8) {
                            if let category = section.category {
                                CategoryHeading(store: store, category: category, count: section.nodes.count,
                                    previous: index > 0 ? sections[index - 1].id : nil,
                                    next: index + 1 < sections.count ? sections[index + 1].id : nil, drag: drag)
                            }
                            if section.nodes.isEmpty {
                                Text("Drop computers here").font(.callout)
                                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                                    .padding(10).frame(maxWidth: .infinity, minHeight: 64)
                                    .background(RoundedRectangle(cornerRadius: 12)
                                        .strokeBorder(.secondary.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                                    .modifier(ComputerDropTarget(drag: drag, store: store, target: .end(section.id)))
                            } else {
                                LazyVGrid(columns: layout.columns(section.nodes.count), alignment: .leading, spacing: layout.gap) {
                                    ForEach(section.nodes) { node in
                                        ComputerTile(node: node, layout: layout, drag: drag, open: { open(node) },
                                                     desktop: { desktop(node) }, terminal: { terminal(node) },
                                                     files: fileAction(for: node)) {
                                            menu(for: node, in: section, arrangement: arrangement)
                                        }
                                        .modifier(ComputerDropTarget(drag: drag, store: store,
                                            target: .before(node.id), width: layout.tileWidth, gap: layout.gap))
                                    }
                                }
                            }
                        }
                        .frame(width: CGFloat(width) * (layout.tileWidth + layout.gap) - layout.gap, alignment: .leading)
                        .id(section.id)
                    }
                }
                .padding(layout.inset)
                .frame(maxWidth: .infinity, alignment: store.search.isEmpty ? .top : .topLeading)
            }
            .onChange(of: store.revealCategory, initial: true) { _, id in
                guard let id else { return }
                reader.scrollTo(id, anchor: .center)
                store.revealCategory = nil
            }
        }
    }

    var body: some View {
        let arrangement = store.catalog.computerArrangement
        let sections = arrangement.sections(store.catalog.nodes, search: store.search)
        VStack(spacing: 0) {
            if let message = store.error {
                HStack {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red).textSelection(.enabled)
                    Spacer()
                    Button { store.error = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Dismiss message")
                }.padding()
            }
            if store.catalog.nodes.isEmpty && sections.isEmpty {
                ContentUnavailableView {
                    Label("No Computers", systemImage: "desktopcomputer")
                } description: {
                    Text("Add a Mac or Linux computer to open its desktop or SSH terminal.")
                        .frame(maxWidth: 320)
                } actions: {
                    Button("Add Computer…") { store.sheet = NodeSheet(kind: .add, node: nil) }
                        .buttonStyle(.borderedProminent)
                    Button("New Category…") { store.categoryEditor = CategoryEditorRequest() }
                }
            } else if sections.isEmpty {
                ContentUnavailableView.search(text: store.search)
            } else {
                GeometryReader { viewport in
                    grid(sections, arrangement: arrangement, size: viewport.size)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $store.categoryEditor) { request in
            CategoryEditor(store: store, request: request)
        }
        .sheet(item: $store.sheet) { selection in
            switch selection.kind {
            case .help: StoreGuide(topic: .help)
            case .privacy: StoreGuide(topic: .privacy)
            case .edit,.add:
                NodeEditor(node: selection.node ?? Node(id: UUID(), name: "", model: "", badge: "", mode: .apple, system: .mac),
                           isNew: selection.kind == .add, inventoryAddress: nil, save: store.save)
            case .widgetLayout: WidgetLayoutEditor(store: store)
            }
        }
        .alert("Remove \(removing?.displayName ?? "computer") from Remote Nodes?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { node in
            Button("Remove", role: .destructive) { do { try store.remove(node) } catch { store.error = error.localizedDescription } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This removes the computer, portrait, saved logins and any SSH private key created for this card. Make sure you have another way to sign in.")
        }
    }
}

private struct ComputerTile<Actions: View>: View {
    let node: Node
    let layout: ComputerLayout
    let drag: ComputerDrag
    let open: () -> Void
    let desktop: () -> Void
    let terminal: () -> Void
    let files: (() -> Void)?
    @ViewBuilder let actions: () -> Actions
    @State private var hovering = false

    private var openLabel: String {
        "Open " + node.displayName + " in " + node.primaryAction.rawValue
    }
    private var openHelp: String {
        "Open " + node.primaryAction.rawValue.lowercased() + " on " + node.displayName
    }

    private func actionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 24, height: 22) }
            .buttonStyle(.borderless)
            .accessibilityLabel(title + node.displayName)
            .help(title + node.displayName)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 0) {
                Button(action: open) {
                    VStack(spacing: layout.tight ? 3 : layout.compact ? 5 : 7) {
                        NodeIcon(node: node, side: layout.portrait)
                            .shadow(color: .black.opacity(0.14), radius: 3, y: 2)
                        Text(node.displayName).font((layout.tileWidth < 126 ? Font.callout : .body).weight(.semibold))
                            .lineLimit(1).truncationMode(.middle)
                        Text(node.endpoint == node.displayName ? node.viewerMode.rawValue : node.endpoint)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.horizontal, layout.horizontalInset)
                    .padding(.vertical, layout.tight ? 5 : layout.compact ? 9 : 14)
                    .frame(maxWidth: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(openLabel)
                .help(openHelp + ". Drag to move this computer.")
                .onDrag { drag.begin(node.id) } preview: {
                    VStack(spacing: 5) {
                        NodeIcon(node: node, side: min(layout.portrait, 64))
                        Text(node.displayName).font(.callout.weight(.semibold)).lineLimit(1)
                    }
                    .padding(10).frame(maxWidth: 180)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
                HStack(spacing: layout.tileWidth < 126 ? 4 : 12) {
                    actionButton("Terminal on ", symbol: "terminal", action: terminal)
                    actionButton("Desktop on ", symbol: "display", action: desktop)
                    if let files { actionButton("Open files on ", symbol: "folder", action: files) }
                }
                .padding(.bottom, layout.tight ? 5 : 9)
            }
            .contextMenu(menuItems: actions)
            Menu(content: actions) {
                Image(systemName: "ellipsis.circle").font(.body)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(.secondary).padding(layout.tileWidth < 126 ? 4 : 7)
            .accessibilityLabel("Manage " + node.displayName)
            .help("Manage " + node.displayName)
        }
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(hovering ? 1 : 0.76))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.primary.opacity(hovering ? 0.16 : 0.07))
                .allowsHitTesting(false)
        }
        .onHover { hovering = $0 }
    }
}
