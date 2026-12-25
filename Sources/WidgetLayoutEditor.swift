import SwiftUI

/// Edit a draft. Neither selecting a portrait nor navigating a preview page
/// opens a connection or changes the page currently shown on the desktop.
struct WidgetLayoutEditor: View {
    @ObservedObject var store: NodeStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: WidgetLayout
    @State private var selection: UUID?
    @State private var page: Int
    @State private var size: WidgetGrid
    @State private var drag = ComputerDrag()
    @State private var error: String?

    init(store: NodeStore, previewSize: WidgetGrid = .medium) {
        self.store = store
        _size = State(initialValue: previewSize)
        _draft = State(initialValue: store.catalog.resolvedWidgetLayout)
        _page = State(initialValue: store.catalog.currentWidgetPage)
    }

    private var custom: Bool { draft.mode == .custom }
    private var width: CGFloat { size == .large ? 148 : 89 }
    private var gap: CGFloat { 4 }
    private var iconSide: CGFloat { min(size.portrait, 64) }

    var body: some View {
        let nodes = store.catalog.widgetNodes(for: draft)
        let visible = store.catalog.widgetPage(page, in: nodes)
        let selected = visible.first(where: { $0.id == selection }) ?? visible.first
        VStack(alignment: .leading, spacing: 14) {
            Label("Widget Layout", systemImage: "square.grid.2x2")
                .font(.title2.weight(.semibold))
            Picker("Widget order", selection: $draft.mode) {
                Text("Follow App Order").tag(WidgetLayout.Mode.followApp)
                Text("Custom Order").tag(WidgetLayout.Mode.custom)
            }
            .labelsHidden().pickerStyle(.segmented)
            Text(custom ? "Drag a portrait or select one to change its position."
                        : "Follows All Computers, including the order of categories.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Picker("Preview", selection: $size) {
                    ForEach(WidgetGrid.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .fixedSize().controlSize(.small)
                .help("Preview the grid for each widget size. Resize the widget on your desktop.")
                Spacer()
                if store.catalog.pages > 1 {
                    Button { page -= 1 } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Previous preview page").disabled(page == 0)
                    Text("\(page + 1) of \(store.catalog.pages)").monospacedDigit().font(.callout)
                    Button { page += 1 } label: { Image(systemName: "chevron.right") }
                        .accessibilityLabel("Next preview page").disabled(page + 1 >= store.catalog.pages)
                } else {
                    Text(nodes.count == 1 ? "1 computer" : "\(nodes.count) computers")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if visible.isEmpty {
                ContentUnavailableView("No Computers", systemImage: "desktopcomputer",
                    description: Text("Add a computer in All Computers to show it here."))
                    .frame(height: 154)
            } else {
                preview(visible, selected: selected?.id)
                if custom, let selected, let index = nodes.firstIndex(where: { $0.id == selected.id }) {
                    movement(selected, at: index, in: nodes)
                } else {
                    Text("Your custom order stays saved when you follow the app.")
                        .font(.callout).foregroundStyle(.secondary).frame(minHeight: 24)
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                if custom && !nodes.isEmpty {
                    Button("Copy App Order") {
                        draft.customOrder = store.catalog.appOrder.map(\.id)
                        revealSelection()
                    }
                    .disabled(nodes == store.catalog.appOrder)
                    .help("Use the current app order as a starting point for your custom layout.")
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft == store.catalog.resolvedWidgetLayout)
            }
        }
        .frame(width: 396, alignment: .leading)
        .padding(20)
        .onChange(of: draft.mode) { _, _ in
            drag = ComputerDrag()
            selection = nil
        }
        .onChange(of: store.catalog.nodes.map(\.id)) { _, _ in
            draft = draft.reconciled(with: store.catalog.nodes)
            page = min(page, store.catalog.pages - 1)
        }
    }

    private func preview(_ nodes: [Node], selected: UUID?) -> some View {
        let columns = Array(repeating: GridItem(.fixed(width), spacing: gap), count: size.columns)
        return LazyVGrid(columns: columns, spacing: gap) {
            ForEach(Array(nodes.enumerated()), id: \.element.id) { offset, node in
                let index = page * Catalog.capacity + offset
                if custom {
                    Button { selection = node.id } label: {
                        tile(node, selected: selected == node.id)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(node.displayName)
                    .accessibilityValue("Position \(index + 1) of \(draft.customOrder.count)")
                    .accessibilityAddTraits(selected == node.id ? .isSelected : [])
                    .accessibilityAction(named: "Move Earlier") { move(node.id, to: index - 1) }
                    .accessibilityAction(named: "Move Later") { move(node.id, to: index + 1) }
                    .help("\(node.displayName) • Position \(index + 1). Drag to move.")
                    .onDrag { drag.begin(node.id) } preview: {
                        tile(node, selected: false)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .modifier(ComputerDropTarget(drag: drag, target: .before(node.id), width: width, gap: gap) {
                        id, destination in
                        guard custom else { return }
                        draft.move(id, to: destination)
                        selection = id
                        revealSelection()
                    })
                } else {
                    tile(node, selected: false).help(node.displayName)
                }
            }
        }
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity)
        .background(.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.primary.opacity(0.10)).allowsHitTesting(false)
        }
    }

    private func tile(_ node: Node, selected: Bool) -> some View {
        VStack(spacing: 3) {
            NodeIcon(node: node, side: iconSide)
            Text(verbatim: node.displayName).font(.system(size: 11, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.72)
        }
        .padding(.horizontal, 3).padding(.vertical, 6)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.accentColor.opacity(selected ? 0.12 : 0)))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 11).strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
    }

    private func movement(_ node: Node, at index: Int, in nodes: [Node]) -> some View {
        HStack(spacing: 8) {
            Text(node.displayName).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            Menu {
                ForEach(nodes.indices, id: \.self) { i in
                    Button("\(i + 1) · \(nodes[i].displayName)") { move(node.id, to: i) }
                        .disabled(i == index)
                }
            } label: {
                Text("Position \(index + 1)").monospacedDigit()
            }
            .fixedSize().help("Move to any position, including on another page.")
            Button { move(node.id, to: index - 1) } label: { Image(systemName: "arrow.left") }
                .accessibilityLabel("Move Earlier").help("Move Earlier")
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(index == 0)
            Button { move(node.id, to: index + 1) } label: { Image(systemName: "arrow.right") }
                .accessibilityLabel("Move Later").help("Move Later")
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(index + 1 == nodes.count)
        }.frame(minHeight: 24)
    }

    private func move(_ id: UUID, to index: Int) {
        guard draft.customOrder.indices.contains(index) else { return }
        draft.move(id, to: index)
        selection = id
        revealSelection()
    }

    private func revealSelection() {
        if let selection, let index = draft.customOrder.firstIndex(of: selection) {
            page = index / Catalog.capacity
        }
    }

    private func save() {
        do {
            try store.saveWidgetLayout(draft)
            dismiss()
        } catch {
            self.error = "Couldn’t save the widget layout. " + error.localizedDescription
        }
    }
}
