import AppKit
import SwiftUI
import ImagePlayground
import UniformTypeIdentifiers

struct PortraitControls: View {
    @Binding var node: Node
    @State private var creating = false
    @State private var problem: String?

    private func select(_ data: Data?, preset: String? = nil) {
        node.avatar = preset
        node.portraitPNG = data
        problem = nil
    }

    var body: some View {
        LabeledContent("Portrait") {
            HStack(spacing: 8) {
                Button("Choose Image…", action: choose)
                Button("Generate Image…") { creating = true }
                Menu {
                    Button("Use Initials") { select(nil) }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuIndicator(.hidden)
                .fixedSize().accessibilityLabel("More portrait choices")
            }.controlSize(.small)
        }
        .sheet(isPresented: $creating) { PortraitComposer { select($0) } }
        if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
        if node.portraitPNG != nil {
            #if RN_LOCAL_INSTALL
            Text("A square copy is saved with this computer.").font(.caption).foregroundStyle(.secondary)
            #else
            Text("A square copy is saved with this computer and shown in the widget.").font(.caption).foregroundStyle(.secondary)
            #endif
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = PortraitArtwork.imageTypes
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Image"
        panel.message = "Remote Nodes crops a square copy from the center. Your original stays unchanged."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { select(try PortraitArtwork.importPhoto(url)) }
        catch { problem = error.localizedDescription }
    }
}

private enum ArtSource: String, Identifiable, Hashable {
    case apple = "Image Playground"
    case handoff = "Another AI client"
    var title: String { rawValue }
    var id: String { rawValue }
}

struct PortraitComposer: View {
    let apply: (Data) -> Void
    @State private var subject = ""
    @State private var source = ArtSource.handoff
    @State private var choices: [ArtSource] = []
    @State private var preview: Data?
    @State private var problem: String?
    @State private var generating: Task<Void, Never>?
    @State private var operationID: UUID?
    @State private var showingPlayground = false
    @State private var copied = false
    @State private var consent = false
    @Environment(\.dismiss) private var dismiss

    private var ready: Bool {
        !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && subject.count <= 280
    }

    var body: some View {
        Group {
            if #available(macOS 15.2, *) {
                AppleArtSheet(subject: subject, presented: $showingPlayground, receive: receive, configure: configure, content: content)
            } else {
                content.onAppear { configure(apple: false) }
            }
        }
        .onDisappear { stop() }
        .onChange(of: source) { _, _ in
            consent = false
            problem = nil
            copied = false
            preview = nil
        }
        .onChange(of: subject) { _, _ in
            copied = false
            consent = false
            problem = nil
            preview = nil
        }
    }

    private func configure(apple: Bool) {
        guard choices.isEmpty else { return }
        var options: [ArtSource] = apple ? [.apple] : []
        options.append(.handoff)
        choices = options
        source = options[0]
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 18) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.quaternary)
                    if let preview, let image = NSImage(data: preview) {
                        Image(nsImage: image).resizable().scaledToFill()
                            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    } else if generating != nil {
                        ProgressView().controlSize(.regular)
                    } else {
                        Image(systemName: "sparkles.rectangle.stack")
                            .font(.system(size: 34, weight: .medium)).foregroundStyle(.tint)
                    }
                }.frame(width: 116, height: 116).accessibilityLabel("Portrait preview")
                VStack(alignment: .leading, spacing: 10) {
                    Text("Generate Image").font(.title2.weight(.semibold))
                    Picker("Create with", selection: $source) {
                        ForEach(choices.isEmpty ? [.handoff] : choices) { option in Text(option.title).tag(option) }
                    }
                    TextField("Describe an image", text: $subject,
                              prompt: Text("A teal owl under the moon"), axis: .vertical)
                        .lineLimit(2...3).textFieldStyle(.roundedBorder)
                    Text("\(subject.count) of 280 characters").font(.caption)
                        .foregroundStyle(subject.count > 280 ? Color.red : Color.secondary)
                }.disabled(generating != nil)
            }

            if source == .apple {
                Text("Refine the idea in Image Playground, then choose an image to preview here.")
                    .foregroundStyle(.secondary)
                Button("Open Image Playground…") { showingPlayground = true }.disabled(!ready)
            } else if source == .handoff {
                Text("Copy the drawing instructions to your signed-in AI client, then paste its JSON answer here. For a photo or an image file, use Choose Image instead.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(copied ? "Copied" : "Copy Drawing Instructions", action: copyBrief).disabled(!ready)
                    Button("Paste Drawing", action: pasteDrawing)
                }
            }
            if !choices.contains(.apple) {
                Text("Image Playground is unavailable on this Mac.").font(.caption).foregroundStyle(.secondary)
            }
            if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Divider()
            HStack {
                #if RN_LOCAL_INSTALL
                Text("Save the computer to keep this portrait.").font(.caption).foregroundStyle(.secondary)
                #else
                Text("Save the computer to update the widget.").font(.caption).foregroundStyle(.secondary)
                #endif
                Spacer()
                Button("Cancel", role: .cancel) { stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Image") {
                    if let preview { apply(preview); dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(preview == nil || generating != nil)
            }
        }.padding(22).frame(width: 510)
    }

    private func copyBrief() {
        do {
            let message = try PortraitDrawing.brief(subject)
            let clipboard = NSPasteboard.general
            clipboard.clearContents()
            copied = clipboard.setString(message, forType: .string)
            problem = copied ? nil : "Couldn’t copy the drawing instructions."
        } catch { problem = error.localizedDescription }
    }

    private func pasteDrawing() {
        do {
            guard let value = NSPasteboard.general.string(forType: .string),
                  value.utf8.count <= PortraitArtwork.drawingLimit else { throw PortraitProblem.art }
            preview = try PortraitDrawing.rasterize(Data(value.utf8))
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func receive(_ url: URL) {
        do { preview = try PortraitArtwork.importPhoto(url); problem = nil }
        catch { problem = error.localizedDescription }
    }

    private func stop() {
        operationID = nil
        generating?.cancel()
        generating = nil
        consent = false
    }

}

@available(macOS 15.2, *)
private struct AppleArtSheet<Content: View>: View {
    let subject: String
    @Binding var presented: Bool
    let receive: (URL) -> Void
    let configure: (Bool) -> Void
    let content: Content
    @Environment(\.supportsImagePlayground) private var supported
    var body: some View {
        content.onAppear { configure(supported) }
        .imagePlaygroundSheet(isPresented: $presented, concept: subject, onCompletion: receive)
    }
}
