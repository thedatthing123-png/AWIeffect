import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PhotosUI
import CoreTransferable
import ImageIO

private struct AssistantPhotoTransfer: Transferable {
    let attachment: AssistantAttachment

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            Self(attachment: try AssistantAttachment.read(received.file))
        }
        FileRepresentation(importedContentType: .movie) { received in
            Self(attachment: try AssistantAttachment.read(received.file))
        }
    }
}

private struct AssistantAttachmentCard: Identifiable {
    let id = UUID()
    let file: AssistantAttachment
    let thumbnail: UIImage?

    init(_ file: AssistantAttachment) {
        self.file = file
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 96] as CFDictionary
        if let type = UTType(filenameExtension: file.ext), type.conforms(to: .image),
           let source = file.data.isEmpty
               ? (try? file.localFile()).flatMap({ CGImageSourceCreateWithURL($0.url as CFURL, nil) })
               : CGImageSourceCreateWithData(file.data as CFData, nil),
           let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, options) {
            thumbnail = UIImage(cgImage: frame)
        } else {
            thumbnail = nil
        }
    }
}

private struct AssistantPanelBounds: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value.append(contentsOf: nextValue()) }
}

private extension View {
    func assistantTouchRegion() -> some View {
        background {
            GeometryReader { bounds in
                Color.clear.preference(key: AssistantPanelBounds.self, value: [bounds.frame(in: .global)])
            }.allowsHitTesting(false)
        }
    }
}

struct AssistantKeySettings: View {
    @ObservedObject private var assistant = AssistantEditor.shared
    @State private var key = ""
    @State private var status = ""
    @State private var saving = false

    var body: some View {
        Section("Editor Assistant") {
            Picker("Provider", selection: Binding(get: { assistant.provider }, set: {
                assistant.selectProvider($0)
                status = ""
            })) {
                ForEach(AssistantProvider.allCases) { provider in Text(provider.rawValue).tag(provider) }
            }
            .disabled(saving || assistant.busy)
            if assistant.provider == .chatGPT {
                Button(AssistantChatGPT.shared.connected ? "Reconnect ChatGPT" : "Continue with ChatGPT") {
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await assistant.connectChatGPT()
                            status = "Connected to GPT-6.2 Sol"
                        } catch { status = error.localizedDescription }
                    }
                }.disabled(saving || assistant.busy)
                if AssistantChatGPT.shared.connected {
                    Button("Disconnect ChatGPT", role: .destructive) {
                        do { try assistant.disconnectChatGPT(); status = "" }
                        catch { status = error.localizedDescription }
                    }.disabled(saving || assistant.busy)
                }
            }
            if assistant.provider == .nvidia {
                nvidiaControls
            }
            if saving { ProgressView("Verifying connection") }
            if !status.isEmpty { Text(status).font(.footnote) }
        }
    }

    private var nvidiaControls: some View {
        SwiftUI.Group {
            SecureField(AssistantKey.read() != nil ? "Replace NVIDIA API key" : "NVIDIA API key", text: $key)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Save & Refresh") {
                saving = true
                Task {
                    defer { saving = false }
                    do {
                        try await assistant.configure(key)
                        key = ""
                        status = "Connected to Nemotron 3 Nano Omni"
                    } catch { status = error.localizedDescription }
                }
            }
            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving || assistant.busy)
            if AssistantKey.read() != nil {
                Button("Remove API key", role: .destructive) {
                    do { try assistant.disable(); status = "" }
                    catch { status = error.localizedDescription }
                }
                .disabled(saving || assistant.busy)
            }
        }
    }
}

struct AssistantOverlay: View {
    let onTouchRegions: ([CGRect]) -> Void
    let onChatOpen: (Bool) -> Void
    @ObservedObject private var assistant = AssistantEditor.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("awi.assistant.catX") private var catX = 1.0
    @AppStorage("awi.assistant.catY") private var catY = 0.62
    @State private var accessory: Int?
    @State private var editsUntilAccessory = Int.random(in: 3...7)
    @GestureState private var catDrag = CGSize.zero
    @GestureState private var panelDrag = CGSize.zero
    @State private var panelOffset = CGSize.zero
    @State private var expanded = false
    @State private var showChats = false
    @State private var open = false
    @State private var prompt = ""
    @State private var rename = false
    @State private var renameTarget: UUID?
    @State private var deleteTarget: AssistantThread?
    @State private var confirmingDelete = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var undoError: String?
    @State private var chatError = ""
    @State private var title = ""
    @State private var revealing: UUID?
    @State private var revealedCharacters = 0
    @State private var picking = false
    @State private var pickingPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var loadingPhotos = false
    @State private var cards: [AssistantAttachmentCard] = []
    @State private var attachmentError = ""
    @State private var previewFile: AssistantChatFile?
    @FocusState private var composing: Bool

    var body: some View {
        GeometryReader { proxy in
            if visible {
                let viewport = proxy.size
                let x = catX * max(1, viewport.width - 76) + 38
                let y = catY * max(1, viewport.height - 76) + 38
                let catCenter = CGPoint(x: bound(x + catDrag.width, 38, viewport.width - 38),
                                        y: bound(y + catDrag.height, 38, viewport.height - 38))
                if open {
                    let width = min(expanded ? 350 : 264, max(1, viewport.width - 16))
                    let height = min(max(1, viewport.height - 16), expanded ? 390 : 222)
                    let left = width / 2 + 8
                    let top = height / 2 + 8
                    let anchorX = viewport.width / 2
                    let anchorY = viewport.height / 2
                    panel(horizontalTravel: max(0, anchorX - left), verticalTravel: max(0, anchorY - top))
                        .frame(width: width, height: height)
                        .assistantTouchRegion()
                        .position(x: bound(bound(anchorX + panelOffset.width, left, viewport.width - left) + panelDrag.width, left, viewport.width - left),
                                  y: bound(bound(anchorY + panelOffset.height, top, viewport.height - top) + panelDrag.height, top, viewport.height - top))
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.92, anchor: .center).combined(with: .opacity))
                } else {
                    launcher { present(beside: catCenter, in: viewport) }
                        .assistantTouchRegion()
                        .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                            .exclusively(before: TapGesture())
                            .updating($catDrag) { value, state, _ in
                                if case .first(let drag) = value { state = drag.translation }
                            }
                            .onEnded { value in
                                switch value {
                                case .first(let drag):
                                    catX = Double(bound((x + drag.translation.width - 38) / max(1, viewport.width - 76), 0, 1))
                                    catY = Double(bound((y + drag.translation.height - 38) / max(1, viewport.height - 76), 0, 1))
                                case .second:
                                    present(beside: catCenter, in: viewport)
                                }
                            })
                        .position(catCenter)
                    if !assistant.status.isEmpty {
                        Button { present(beside: catCenter, in: viewport) } label: {
                            HStack(spacing: 7) {
                                if assistant.busy {
                                    ProgressView().tint(Theme.accentGlow).scaleEffect(0.7)
                                } else {
                                    Image(systemName: assistant.status == "Done" ? "checkmark.circle.fill" :
                                            assistant.status == "Needs attention" ? "exclamationmark.circle" : "pause.circle")
                                        .foregroundStyle(Theme.accentGlow)
                                }
                                Text(assistant.status)
                                    .contentTransition(.opacity)
                                    .lineLimit(1)
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 11)
                            .frame(minHeight: 36)
                            .background(.regularMaterial, in: Capsule())
                            .overlay { Capsule().strokeBorder(Theme.accentGlow.opacity(0.35)).allowsHitTesting(false) }
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: assistant.status)
                        }
                        .buttonStyle(.plain)
                        .frame(width: 160)
                        .assistantTouchRegion()
                        .position(x: bound(catCenter.x, 92, viewport.width - 92),
                                  y: bound(catCenter.y - 48, 20, viewport.height - 20))
                    }
                }
            }
        }
        .onPreferenceChange(AssistantPanelBounds.self, perform: onTouchRegions)
        .onChange(of: open) { _, open in onChatOpen(open) }
        .onChange(of: composing) { _, focused in if focused { onChatOpen(true) } }
        .onDisappear { onTouchRegions([]); onChatOpen(false) }
        .sheet(item: $previewFile) { file in
            AssistantChatFilePreview(file: file)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            do {
                attachmentError = ""
                let urls = try result.get()
                let available = AssistantAttachment.maxCount - cards.count
                let chat = assistant.selected
                loadingPhotos = true
                Task {
                    defer { loadingPhotos = false }
                    for url in urls.prefix(available) {
                        do {
                            let file = try await Task.detached(priority: .userInitiated) {
                                try AssistantAttachment.read(url)
                            }.value
                            guard assistant.enabled, assistant.selected == chat else { return }
                            try addAttachment(file)
                        } catch {
                            guard assistant.enabled, assistant.selected == chat else { return }
                            attachmentError = error.localizedDescription
                        }
                    }
                    if urls.count > available { attachmentError = "Up to \(AssistantAttachment.maxCount) files per message. Check the selected files before sending." }
                }
            } catch { attachmentError = error.localizedDescription }
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photoItems,
                      maxSelectionCount: max(1, AssistantAttachment.maxCount - cards.count),
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            attachmentError = ""
            loadingPhotos = true
            let chat = assistant.selected
            Task {
                defer { loadingPhotos = false }
                for item in items {
                    do {
                        guard let loaded = try await item.loadTransferable(type: AssistantPhotoTransfer.self) else {
                            throw AssistantFailure.message("This photo or video could not be loaded.")
                        }
                        guard assistant.enabled, assistant.selected == chat else { return }
                        try addAttachment(loaded.attachment)
                    } catch {
                        guard assistant.enabled, assistant.selected == chat else { return }
                        attachmentError = error.localizedDescription
                    }
                }
            }
        }
        .alert("Couldn’t undo message", isPresented: Binding(get: { undoError != nil }, set: { if !$0 { undoError = nil } })) {
            Button("OK", role: .cancel) { undoError = nil }
        } message: {
            Text(undoError ?? "")
        }
        .alert("Rename chat", isPresented: $rename) {
            TextField("Chat name", text: $title)
            Button("Save") { if let renameTarget { assistant.rename(title, chatID: renameTarget) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete chat?", isPresented: $confirmingDelete, presenting: deleteTarget) { chat in
            Button("Delete", role: .destructive) {
                do {
                    let wasSelected = chat.id == assistant.selected
                    try assistant.deleteChat(chat.id)
                    if wasSelected { resetComposer(closeDrawer: false) }
                } catch { chatError = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { chat in
            Text("Delete “\(chat.name)” and its saved references?")
        }
        .onChange(of: assistant.enabled) { _, enabled in
            if !enabled { open = false; composing = false; resetComposer() }
        }
        .onChange(of: assistant.status) { _, status in
            if status == "Done" {
                if !open { UIAccessibility.post(notification: .announcement, argument: "Editor assistant finished") }
                editsUntilAccessory -= 1
                if editsUntilAccessory <= 0 {
                    editsUntilAccessory = Int.random(in: 3...7)
                    changeAccessory()
                }
            }
        }
        .task(id: assistant.enabled && !assistant.busy && !isUITesting) {
            guard assistant.enabled, !assistant.busy, !isUITesting else { return }
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(Int.random(in: 25...55)))
                    guard !assistant.busy else { return }
                    changeAccessory()
                }
            } catch {}
        }
    }

    private var visible: Bool {
        #if DEBUG
        if isUITesting && ProcessInfo.processInfo.arguments.contains("-uiTesting-assistantStudioOverlay") { return true }
        #endif
        return assistant.enabled
    }

    private func bound(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        min(max(lower, upper), max(lower, value))
    }

    private func present(beside cat: CGPoint, in viewport: CGSize) {
        expanded = false
        let width = min(264, max(1, viewport.width - 16))
        let height = min(222, max(1, viewport.height - 16))
        let x = bound(cat.x, width / 2 + 8, viewport.width - width / 2 - 8)
        let direction: CGFloat = cat.y > viewport.height / 2 ? -1 : 1
        let y = bound(cat.y + direction * (height / 2 + 38), height / 2 + 8, viewport.height - height / 2 - 8)
        panelOffset = CGSize(width: x - viewport.width / 2, height: y - viewport.height / 2)
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85)) { open = true }
    }

    private func changeAccessory() {
        let options: [Int?] = [nil, 0, 1, 2, 3, 4, 5]
        accessory = options.filter { $0 != accessory }.randomElement() ?? nil
    }

    private func launcher(open: @escaping () -> Void) -> some View {
        AssistantCat(accessory: accessory, busy: assistant.busy, finished: assistant.status == "Done", inChat: false)
            .frame(width: 64, height: 64)
            .contentShape(Rectangle())
            .accessibilityLabel("Open Editor Assistant")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }
    }

    private func panel(horizontalTravel: CGFloat, verticalTravel: CGFloat) -> some View {
        VStack(spacing: 0) {
            header(horizontalTravel: horizontalTravel, verticalTravel: verticalTravel)
            Divider().opacity(0.5)
            if showChats {
                chatDrawer
                    .transition(.opacity)
            } else {
                conversation
                composer
            }
        }
        .background(Theme.surface.opacity(reduceTransparency ? 1 : 0.70), in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.accentGlow.opacity(0.23)).allowsHitTesting(false))
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .contentShape(RoundedRectangle(cornerRadius: 24))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 7)
        .accessibilityIdentifier("editor-assistant-panel")
    }

    private var conversation: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if assistant.thread?.messages.isEmpty != false {
                        Text("Paws on the timeline. What are we making?")
                            .font(.headline).foregroundStyle(.primary)
                    }
                    ForEach(assistant.thread?.messages ?? []) { message in
                        VStack(alignment: .leading, spacing: 6) {
                            if let file = message.file {
                                HStack(spacing: 8) {
                                    Button {
                                        composing = false
                                        previewFile = file
                                    } label: {
                                        Label(file.name, systemImage: "doc.text")
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(2)
                                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityHint("Opens a preview")
                                    ShareLink(item: file.url) {
                                        Image(systemName: "square.and.arrow.up")
                                            .frame(width: 44, height: 44)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Share \(file.name)")
                                }
                            } else {
                                if assistant.thread?.pinnedBriefID == message.id {
                                    Label("Creative brief", systemImage: "pin.fill").font(.caption2).foregroundStyle(Theme.accent)
                                }
                                messageText(message)
                            }
                        }
                            .font(.subheadline)
                            .textSelection(.enabled)
                            .padding(9)
                            .background(message.role == "user" ? Theme.accent.opacity(0.19) : .clear,
                                        in: RoundedRectangle(cornerRadius: 12))
                            .frame(maxWidth: .infinity, alignment: message.role == "user" ? .trailing : .leading)
                            .contextMenu {
                                Button("Copy text", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                                if message.role == "assistant" {
                                    Button("Approve this pass", systemImage: "hand.thumbsup") {
                                        assistant.ratePass(message.id, approved: true)
                                    }.disabled(assistant.busy)
                                    Button("Needs work", systemImage: "hand.thumbsdown") {
                                        assistant.ratePass(message.id, approved: false)
                                    }.disabled(assistant.busy)
                                }
                                if message.role == "user" {
                                    Button(assistant.thread?.pinnedBriefID == message.id ? "Unpin brief" : "Pin as creative brief",
                                           systemImage: assistant.thread?.pinnedBriefID == message.id ? "pin.slash" : "pin") {
                                        assistant.toggleBrief(message.id)
                                    }
                                    .disabled(assistant.busy)
                                    Button("Reuse in composer", systemImage: "text.insert") { appendDraft(message.text) }
                                        .disabled(assistant.busy)
                                    Button("Undo Message", systemImage: "arrow.uturn.backward") {
                                        do { _ = try assistant.undoMessage(message.id) }
                                        catch { undoError = error.localizedDescription }
                                    }
                                    .disabled(assistant.busy)
                                }
                            }
                            .id(message.id)
                    }
                }
                .padding(12)
            }
            .onChange(of: assistant.thread?.messages.last?.id) { _, id in
                guard let id else { return }
                if !reduceMotion, !UIAccessibility.isVoiceOverRunning, assistant.busy, assistant.thread?.messages.last?.role == "assistant" {
                    revealedCharacters = 0
                    revealing = id
                }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { scroll.scrollTo(id, anchor: .bottom) }
            }
            .onAppear {
                if let id = assistant.thread?.messages.last?.id { scroll.scrollTo(id, anchor: .bottom) }
            }
            .task(id: revealing) {
                guard let revealing, let message = assistant.thread?.messages.last, message.id == revealing else { return }
                let count = message.text.count
                for step in 1...12 {
                    guard !Task.isCancelled else { return }
                    revealedCharacters = count * step / 12
                    do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                }
                self.revealing = nil
            }
        }
    }

    private func messageText(_ message: AssistantMessage) -> Text {
        if message.id == revealing, revealedCharacters < message.text.count {
            return Text(String(message.text.prefix(revealedCharacters)) + "▍")
        }
        guard message.role == "assistant",
              let markdown = try? AttributedString(markdown: message.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return Text(message.text)
        }
        return Text(markdown)
    }

    private func header(horizontalTravel: CGFloat, verticalTravel: CGFloat) -> some View {
        HStack(spacing: 5) {
            AssistantCat(accessory: accessory, busy: assistant.busy, finished: assistant.status == "Done", inChat: true)
                .frame(width: 36, height: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(assistant.thread?.name ?? "Editor Assistant").font(.subheadline.weight(.semibold)).lineLimit(1)
                if !assistant.status.isEmpty {
                    Text(assistant.status).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .updating($panelDrag) { value, state, _ in state = value.translation }
                .onEnded { value in
                    panelOffset.width = bound(bound(panelOffset.width, -horizontalTravel, horizontalTravel) + value.translation.width, -horizontalTravel, horizontalTravel)
                    panelOffset.height = bound(bound(panelOffset.height, -verticalTravel, verticalTravel) + value.translation.height, -verticalTravel, verticalTravel)
                })
            tool(showChats ? "sidebar.left" : "list.bullet", label: showChats ? "Close chats" : "Show chats") {
                composing = false
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showChats.toggle() }
            }
            .disabled(assistant.busy)
            tool(expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                 label: expanded ? "Shrink chat" : "Expand chat") {
                withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85)) { expanded.toggle() }
            }
            tool("minus", label: "Minimize chat") {
                composing = false
                revealing = nil
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { showChats = false; open = false }
            }
        }
        .padding(.horizontal, 9)
    }

    private var chatDrawer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Chats").font(.subheadline.bold())
                Spacer()
                Button {
                    assistant.newChat()
                    resetComposer()
                } label: {
                    Label("New chat", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.padding(.leading, 12)
            if !chatError.isEmpty {
                Text(chatError).font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(assistant.threads) { chat in
                        Button {
                            assistant.selected = chat.id
                            resetComposer()
                        } label: {
                            HStack {
                                Text(chat.name).lineLimit(1)
                                Spacer()
                                if chat.id == assistant.selected {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                        .accessibilityHidden(true)
                                }
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(chat.id == assistant.selected ? Color.green.opacity(0.10) : .clear)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(chat.id == assistant.selected ? .isSelected : [])
                            .contextMenu {
                                Button("Rename chat", systemImage: "pencil") {
                                    renameTarget = chat.id
                                    title = chat.name
                                    rename = true
                                }
                                Button("Delete chat", systemImage: "trash", role: .destructive) {
                                    deleteTarget = chat
                                    confirmingDelete = true
                                }
                            }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("assistant-chat-list")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func resetComposer(closeDrawer: Bool = true) {
        prompt = ""; cards = []; attachmentError = ""; chatError = ""; revealing = nil
        if closeDrawer { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showChats = false } }
    }

    private func addAttachment(_ file: AssistantAttachment) throws {
        guard cards.count < AssistantAttachment.maxCount else {
            throw AssistantFailure.message("Use up to \(AssistantAttachment.maxCount) attachments per message.")
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            cards.append(AssistantAttachmentCard(file))
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !cards.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        Text("\(cards.count)/\(AssistantAttachment.maxCount)").font(.caption2.monospacedDigit())
                        ForEach(cards) { card in
                            HStack(spacing: 5) {
                                if let thumbnail = card.thumbnail {
                                    Image(uiImage: thumbnail).resizable().scaledToFill()
                                        .frame(width: 26, height: 26).clipShape(RoundedRectangle(cornerRadius: 5))
                                } else {
                                    let type = UTType(filenameExtension: card.file.ext)
                                    Image(systemName: type?.conforms(to: .movie) == true ? "film" :
                                            type?.conforms(to: .audio) == true ? "waveform" : "doc")
                                        .frame(width: 26)
                                }
                                Text(card.file.name).font(.caption2).lineLimit(1)
                                    .frame(maxWidth: 76, alignment: .leading)
                                Button {
                                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                        cards.removeAll { $0.id == card.id }
                                    }
                                    attachmentError = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 17))
                                        .frame(width: 36, height: 40)
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityLabel("Remove \(card.file.name)")
                            }
                            .padding(.leading, 6)
                            .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 9))
                            .transition(.scale(scale: 0.94).combined(with: .opacity))
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .frame(height: 40)
            }
            if loadingPhotos { ProgressView("Loading media").font(.caption2) }
            if !attachmentError.isEmpty { Text(attachmentError).font(.caption2).lineLimit(1) }
            TextField("Ask your editor", text: $prompt, axis: .vertical)
                .focused($composing).lineLimit(1...2).font(.subheadline)
                .submitLabel(.send).onSubmit(sendMessage)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 13))
            HStack(spacing: 2) {
                Menu {
                    Button("Photos", systemImage: "photo.on.rectangle") { composing = false; pickingPhotos = true }
                    Button("Files", systemImage: "folder") { composing = false; picking = true }
                } label: {
                    Image(systemName: "plus").font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add attachments")
                .disabled(assistant.busy || loadingPhotos || cards.count >= AssistantAttachment.maxCount)
                tool("arrow.down.right.and.arrow.up.left", label: "Compact context") { assistant.compact() }
                    .disabled(assistant.busy || assistant.thread?.messages.isEmpty != false)
                editShortcuts
                Spacer(minLength: 0)
                let percent = min(100, max(0, Double(assistant.usedTokens) / Double(assistant.contextLimit) * 100))
                let text = percent > 0 && percent < 1 ? "<1%" : String(format: "%.0f%%", percent)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(expanded ? "Context \(text)" : text).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
                    ProgressView(value: percent, total: 100).frame(width: expanded ? 68 : 40)
                }
                .accessibilityLabel("\(assistant.contextIsMeasured ? "Peak context since compacting this chat" : "Estimated context") \(text)")
                .accessibilityValue("\(assistant.usedTokens.formatted()) of \(assistant.contextLimit.formatted()) tokens")
                if assistant.busy {
                    tool("stop.fill", label: "Stop") { assistant.stop() }
                } else {
                    tool("arrow.up.circle.fill", label: "Send") {
                        sendMessage()
                    }
                    .foregroundStyle(Theme.accent)
                    .disabled(loadingPhotos || (cards.isEmpty && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 3)
    }

    private func appendDraft(_ text: String) {
        prompt += (prompt.isEmpty ? "" : "\n") + text
        composing = true
    }

    private var editShortcuts: some View {
        Menu {
            Section("Review") {
                Button("Inspect cut here", systemImage: "film") {
                    let time = AILink.shared.editor?.currentTime ?? 0
                    appendDraft("Review the cut at \(String(format: "%.4f", time)) seconds with review_cut. Judge continuity and timing. Give feedback only.")
                }.disabled(AILink.shared.editor == nil)
                Button("Compare reference", systemImage: "rectangle.split.2x1") {
                    appendDraft("Compare the reference and rendered project at corresponding moments. Show me the biggest visual mismatch before changing anything.")
                }
                Button("Check playback", systemImage: "speedometer") {
                    appendDraft("Check playback_report and preview_quality. Diagnose lag with the available evidence. Leave settings and export untouched.")
                }
            }
            Section("Prepare") {
                Button("Time vocals", systemImage: "waveform") {
                    appendDraft("Transcribe the full recording with word times. Flag uncertain passages and make a timestamped transcript file. Leave my timeline unchanged.")
                }
                Button("Prep artwork", systemImage: "pencil.tip.crop.circle") {
                    appendDraft("Inspect the artwork and separate only the parts that need independent movement. Preserve the original linework, redraw hidden overlap and review the assembled result. Leave animation to me.")
                }
                Button("Plan sequence", systemImage: "square.stack.3d.up") {
                    appendDraft("Plan the sequence around my brief. Describe the opening, the visual handoffs and the ending. No timeline changes yet.")
                }
            }
        } label: {
            Image(systemName: "wand.and.stars").font(.system(size: 16, weight: .medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Editor shortcuts").disabled(assistant.busy)
    }

    private func sendMessage() {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !assistant.busy, !loadingPhotos, !text.isEmpty || !cards.isEmpty else { return }
        assistant.send(text.isEmpty ? "Review these attachments." : text, attachments: cards.map(\.file))
        resetComposer()
        composing = false
    }

    private func tool(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: label == "Send" ? 28 : 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
            .buttonStyle(.plain).accessibilityLabel(label)
    }
}

private struct AssistantCat: View {
    let accessory: Int?
    let busy: Bool
    let finished: Bool
    let inChat: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var celebrating = false
    @State private var lift: CGFloat = 0
    @State private var lastAccessory: Int?

    private static let artwork = Bundle.main.url(forResource: "AssistantCat", withExtension: "png")
        .flatMap { UIImage(contentsOfFile: $0.path) }
    private static let dockFrames = atlas("AssistantCatDock", split: 490)
    private static let chatFrames = atlas("AssistantCatChat")
    private static let wardrobeFrames = atlas("AssistantCatWardrobe")
    private static let wardrobePortraits = wardrobeFrames.map { image in
        guard let source = image.cgImage,
              let portrait = source.cropping(to: CGRect(x: 0, y: 0, width: source.width,
                                                       height: source.height * 69 / 100)) else { return image }
        return UIImage(cgImage: portrait)
    }

    private static func atlas(_ name: String, split: Int? = nil) -> [UIImage] {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let sheet = UIImage(contentsOfFile: url.path)?.cgImage else { return [] }
        let rowBreak = split ?? sheet.height / 2
        return (0..<6).compactMap { index in
            let column = index % 3, row = index / 3
            let width = sheet.width / 3
            // The generated poses drift horizontally across columns. Align their face centers.
            let x = column * width + (1 - column) * 24
            let rowStart = row == 0 ? 0 : rowBreak
            let rowEnd = row == 0 ? rowBreak : sheet.height
            return sheet.cropping(to: CGRect(x: x, y: rowStart, width: width,
                                             height: rowEnd - rowStart)).map { UIImage(cgImage: $0) }
        }
    }

    var body: some View {
        animatedArtwork
        .task(id: finished) {
            celebrating = finished
            guard finished else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                celebrating = false
            } catch {}
        }
        .offset(y: lift)
        .task(id: accessory) {
            let changed = lastAccessory != accessory
            lastAccessory = accessory
            guard changed, !reduceMotion, !isUITesting else { return }
            withAnimation(.easeOut(duration: 0.12)) { lift = inChat ? -3 : -8 }
            do { try await Task.sleep(for: .milliseconds(120)) }
            catch { return }
            withAnimation(.spring(response: 0.32, dampingFraction: 0.52)) { lift = 0 }
        }
    }

    @ViewBuilder private var animatedArtwork: some View {
        if reduceMotion || isUITesting {
            pose(at: 0)
        } else {
            SwiftUI.TimelineView(PeriodicTimelineSchedule(from: Date(), by: 1.0 / 12.0)) { tick in
                animatedPose(at: tick.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func animatedPose(at time: TimeInterval) -> some View {
        let sway = busy ? sin(time * 4) : sin(time * 1.5) * 0.3
        return pose(at: time)
            .rotationEffect(.degrees(sway * 2), anchor: .bottom)
            .offset(y: CGFloat(sway) * (inChat ? 0.5 : 1.5))
    }

    private func frame(at time: TimeInterval) -> UIImage? {
        if !busy, !celebrating, let accessory {
            let wardrobe = inChat ? Self.wardrobePortraits : Self.wardrobeFrames
            if wardrobe.count == 6 { return wardrobe[accessory] }
        }
        let frames = inChat ? Self.chatFrames : Self.dockFrames
        guard frames.count == 6 else { return Self.artwork }
        if celebrating { return frames[5] }
        if busy {
            let focus = time.truncatingRemainder(dividingBy: 3.2)
            return frames[focus < 2.7 ? 3 : 4]
        }
        let cycle = time.truncatingRemainder(dividingBy: 4.8)
        if inChat {
            return frames[cycle < 0.16 ? 1 : (cycle < 0.25 ? 2 : 0)]
        }
        if cycle < 4.5 { return frames[0] }
        if cycle < 4.6 || cycle >= 4.7 { return frames[1] }
        return frames[2]
    }

    @ViewBuilder private func pose(at time: TimeInterval) -> some View {
        if let artwork = frame(at: time) {
            Image(uiImage: artwork).resizable().scaledToFit()
        } else {
            Image(systemName: "cat.fill").resizable().scaledToFit().padding(7)
        }
    }
}
