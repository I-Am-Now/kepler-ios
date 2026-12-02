import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ChatView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    let launchContext: ChatLaunchContext

    @State private var hasInitialized = false
    @State private var displayTitle: String = ""
    @State private var conversationId: String?
    @State private var workspacePath: String = AppSettings.defaultWorkspacePath
    @State private var selectedModel: String = AppSettings.defaultModelName
    @State private var selectedMode: String = AppSettings.defaultExecutionMode

    @State private var messages: [ChatMessage] = []
    @State private var draftText: String = ""
    @FocusState private var isComposerFocused: Bool
    @State private var isLoadingHistory = false

    // Attachments state
    @State private var pendingAttachments: [PendingAttachment] = []
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showCameraPicker = false
    @State private var showFileImporter = false
    @State private var isUploadingAttachments = false
    @State private var uploadStatusText: String = ""
    @State private var previewImageItem: AttachmentPreviewItem?

    // Decoupled run & live telemetry state
    @State private var isStreaming = false
    @State private var activeRunId: String?
    @State private var activeAssistantMessageId: String?
    @State private var lastSeq: Int = 0
    @State private var runStartedAt: Date?
    @State private var currentActivity: String = ""
    @State private var liveSteps: [RunStep] = []
    @State private var showStepsDrawer = false
    @State private var isReconnecting = false
    @State private var errorBanner: String?
    @State private var streamTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            KeplerTheme.pageSurface.ignoresSafeArea()

            VStack(spacing: 0) {
                contextHeader

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            if isLoadingHistory {
                                ProgressView("Loading session transcript...")
                                    .padding(.top, 32)
                            } else if messages.isEmpty {
                                emptySessionPrompt
                            } else {
                                ForEach(messages) { msg in
                                    MessageBubble(message: msg) { att, img in
                                        previewImageItem = AttachmentPreviewItem(
                                            id: att.id,
                                            filename: att.filename,
                                            image: img
                                        )
                                    }
                                    .id(msg.id)
                                }
                            }

                            if isStreaming || !liveSteps.isEmpty {
                                liveActivityCard
                                    .id("live-activity")
                            }

                            Color.clear.frame(height: 10).id("bottom-anchor")
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    .scrollBounceBehavior(.always)
                    .scrollDismissesKeyboard(.interactively)
                    .onTapGesture {
                        isComposerFocused = false
                    }
                    .refreshable {
                        if let cid = conversationId, !isStreaming {
                            await loadHistory(conversationId: cid, showSpinner: false)
                        } else if let rid = activeRunId {
                            await recoverRun(runId: rid)
                        }
                    }
                    .onChange(of: messages.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }
                    .onChange(of: messages.last?.content) { _, _ in
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                    .onChange(of: liveSteps.count) { _, _ in
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                }

                if let errorBanner {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(KeplerTheme.statusError)
                        Text(errorBanner)
                            .font(.caption)
                            .foregroundStyle(KeplerTheme.mainInk)
                            .lineLimit(3)
                        Spacer()
                        Button("Dismiss") { self.errorBanner = nil }
                            .font(.caption.weight(.semibold))
                    }
                    .padding(12)
                    .background(KeplerTheme.statusError.opacity(0.12))
                }

                composerBar
            }
        }
        .navigationTitle(displayTitle.isEmpty ? launchContext.title : displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let cid = conversationId, !isStreaming {
                    Button {
                        Task { await loadHistory(conversationId: cid, showSpinner: false) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh transcript")
                }

                Menu {
                    Section("Session") {
                        Button {
                            startFreshChat()
                        } label: {
                            Label("New Chat in This Project", systemImage: "square.and.pencil")
                        }
                    }

                    Section("Model") {
                        ForEach(appState.availableModels, id: \.self) { model in
                            Button {
                                selectedModel = model
                                Haptics.light()
                            } label: {
                                if model == selectedModel {
                                    Label(model, systemImage: "checkmark")
                                } else {
                                    Text(model)
                                }
                            }
                        }
                    }

                    Section("Execution Mode") {
                        ForEach(appState.availableModes, id: \.self) { mode in
                            Button {
                                selectedMode = mode
                                Haptics.light()
                            } label: {
                                if mode == selectedMode {
                                    Label(AppSettings.modeDisplayName(mode), systemImage: "checkmark")
                                } else {
                                    Text(AppSettings.modeDisplayName(mode))
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel("Model and mode")
            }
        }
        .task {
            guard !hasInitialized else { return }
            hasInitialized = true
            displayTitle = launchContext.title
            conversationId = launchContext.conversationId
            workspacePath = launchContext.workspacePath
            selectedModel = appState.settings.selectedModel
            selectedMode = appState.settings.executionMode

            if !launchContext.forceNew {
                let initialRunId = launchContext.activeRunId
                    ?? appState.cache.activeRunId(forConversation: conversationId, workspacePath: workspacePath)

                // Immediately show cached transcript so reopening a window never flashes blank
                let cached = appState.cache.cachedMessages(conversationId: conversationId, runId: initialRunId)
                if !cached.isEmpty {
                    messages = cached
                }
                draftText = appState.cache.draft(forKey: draftKey)

                if let cid = conversationId, !cid.isEmpty {
                    await loadHistory(conversationId: cid, showSpinner: messages.isEmpty)
                }

                let runToAttach = launchContext.activeRunId
                    ?? activeRunId
                    ?? appState.cache.activeRunId(forConversation: conversationId, workspacePath: workspacePath)
                if let existingRun = runToAttach, !existingRun.isEmpty {
                    await attachToExistingRun(runId: existingRun)
                }
            } else {
                draftText = appState.cache.draft(forKey: draftKey)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                persistLocalState()
                return
            }
            if let rid = activeRunId, isStreaming {
                Task { await recoverRun(runId: rid) }
            } else if let cid = conversationId, !isStreaming {
                Task { await loadHistory(conversationId: cid, showSpinner: false) }
            }
        }
        .onDisappear {
            persistLocalState()
            streamTask?.cancel()
            Task { await appState.refreshAll(silent: true) }
        }
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $selectedPhotoItems,
            maxSelectionCount: max(1, 10 - pendingAttachments.count),
            matching: .images,
            photoLibrary: .shared()
        )
        .onChange(of: selectedPhotoItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            let itemsToLoad = newItems
            selectedPhotoItems = []
            Task { await loadSelectedPhotos(itemsToLoad) }
        }
        .fullScreenCover(isPresented: $showCameraPicker) {
            CameraPickerView { image in
                let stamp = Int(Date().timeIntervalSince1970)
                if let att = AttachmentPreparer.prepareImage(image, suggestedName: "camera-\(stamp).jpg") {
                    appendPendingAttachment(att)
                }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(item: $previewImageItem) { item in
            AttachmentLightboxView(item: item)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleFileImport(result)
        }
    }

    private var contextHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .font(.caption)
                .foregroundStyle(KeplerTheme.tealAction)
            Text(abbreviatePath(workspacePath))
                .font(.caption.monospaced())
                .foregroundStyle(KeplerTheme.secondaryInk)
                .lineLimit(1)
            Spacer()
            if selectedMode != "standard" {
                Text(AppSettings.modeDisplayName(selectedMode))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(KeplerTheme.tealAction.opacity(0.15), in: Capsule())
                    .foregroundStyle(KeplerTheme.tealAction)
            }
            Text(shortModelName(selectedModel))
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(KeplerTheme.secondarySurface, in: Capsule())
                .foregroundStyle(KeplerTheme.goldEmphasis)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(KeplerTheme.elevatedSurface)
        .overlay(alignment: .bottom) {
            Divider().background(KeplerTheme.borderSubtle)
        }
    }

    private var liveActivityCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showStepsDrawer.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    if isStreaming {
                        ProgressView()
                            .controlSize(.small)
                            .tint(isReconnecting ? KeplerTheme.statusWarning : KeplerTheme.tealAction)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(KeplerTheme.statusSuccess)
                    }

                    Text(currentActivity.isEmpty ? "Working on Mac..." : currentActivity)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(KeplerTheme.mainInk)
                        .lineLimit(1)

                    Spacer()

                    if !liveSteps.isEmpty {
                        Text("\(liveSteps.count) \(liveSteps.count == 1 ? "step" : "steps")")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(KeplerTheme.secondaryInk)
                    }

                    if isStreaming, let start = runStartedAt {
                        TimelineView(.periodic(from: start, by: 1.0)) { context in
                            Text(formatElapsed(context.date.timeIntervalSince(start)))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(KeplerTheme.secondaryInk)
                        }
                    }

                    if !liveSteps.isEmpty {
                        Image(systemName: showStepsDrawer ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(KeplerTheme.secondaryInk)
                    }
                }
            }
            .buttonStyle(.plain)

            if showStepsDrawer && !liveSteps.isEmpty {
                Divider().background(KeplerTheme.borderSubtle)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(liveSteps) { step in
                        HStack(spacing: 8) {
                            Image(systemName: step.isDone ? "checkmark.circle.fill" : "circle.dotted")
                                .font(.caption2)
                                .foregroundStyle(step.isDone ? KeplerTheme.statusSuccess : KeplerTheme.tealAction)
                            Text(step.label)
                                .font(.caption)
                                .foregroundStyle(KeplerTheme.secondaryInk)
                                .lineLimit(1)
                            Spacer()
                            if let dur = step.durationSeconds {
                                Text(String(format: "%.1fs", dur))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(KeplerTheme.secondaryInk.opacity(0.8))
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(KeplerTheme.secondarySurface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isReconnecting ? KeplerTheme.statusWarning.opacity(0.6) : KeplerTheme.borderSubtle, lineWidth: 1)
        )
    }

    private var emptySessionPrompt: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ready in \(launchContext.title)")
                .font(.headline)
                .foregroundStyle(KeplerTheme.mainInk)
            Text("Messages run directly on your Mac and keep going even if you lock your iPhone.")
                .font(.subheadline)
                .foregroundStyle(KeplerTheme.secondaryInk)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KeplerTheme.secondarySurface, in: RoundedRectangle(cornerRadius: 12))
        .padding(.top, 16)
    }

    private var canSend: Bool {
        (!draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingAttachments.isEmpty)
            && !isUploadingAttachments
    }

    private var composerBar: some View {
        VStack(spacing: 0) {
            if !pendingAttachments.isEmpty {
                pendingAttachmentsStrip
            }

            if isUploadingAttachments && !uploadStatusText.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(uploadStatusText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(KeplerTheme.secondaryInk)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }

            HStack(alignment: .bottom, spacing: 10) {
                Menu {
                    Button {
                        isComposerFocused = false
                        showPhotoPicker = true
                    } label: {
                        Label("Photo Library", systemImage: "photo.on.rectangle.angled")
                    }

                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button {
                            isComposerFocused = false
                            showCameraPicker = true
                        } label: {
                            Label("Take Photo", systemImage: "camera")
                        }
                    }

                    Button {
                        isComposerFocused = false
                        showFileImporter = true
                    } label: {
                        Label("Choose File", systemImage: "doc")
                    }

                    if UIPasteboard.general.hasImages {
                        Divider()
                        Button {
                            pasteClipboardImage()
                        } label: {
                            Label("Paste Image", systemImage: "doc.on.clipboard")
                        }
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(
                            (isStreaming || isUploadingAttachments)
                                ? KeplerTheme.secondaryInk.opacity(0.35)
                                : KeplerTheme.tealAction
                        )
                }
                .disabled(isStreaming || isUploadingAttachments || pendingAttachments.count >= 10)
                .accessibilityLabel("Attach photo or file")

                TextField(
                    pendingAttachments.isEmpty ? "Message Kepler..." : "Add a note or tap send...",
                    text: $draftText,
                    axis: .vertical
                )
                .focused($isComposerFocused)
                .lineLimit(1...6)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(KeplerTheme.secondarySurface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(KeplerTheme.borderSubtle, lineWidth: 1)
                )

                if isStreaming {
                    Button {
                        cancelStreaming()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(KeplerTheme.statusError)
                    }
                    .accessibilityLabel("Stop Kepler")
                } else {
                    Button {
                        sendMessage()
                    } label: {
                        if isUploadingAttachments {
                            ProgressView()
                                .frame(width: 32, height: 32)
                        } else {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 32))
                                .foregroundStyle(
                                    canSend
                                        ? KeplerTheme.tealAction
                                        : KeplerTheme.secondaryInk.opacity(0.4)
                                )
                        }
                    }
                    .disabled(!canSend)
                    .accessibilityLabel("Send message")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(KeplerTheme.elevatedSurface)
        .overlay(alignment: .top) {
            Divider().background(KeplerTheme.borderSubtle)
        }
    }

    private var pendingAttachmentsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(pendingAttachments) { item in
                    ZStack(alignment: .topTrailing) {
                        if item.isImage,
                           let thumbData = item.thumbnailData,
                           let uiImage = UIImage(data: thumbData)
                        {
                            VStack(spacing: 4) {
                                Image(uiImage: uiImage)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 62, height: 62)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10)
                                            .stroke(KeplerTheme.borderSubtle, lineWidth: 1)
                                    )
                                Text(item.formattedSize)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(KeplerTheme.secondaryInk)
                                    .lineLimit(1)
                            }
                            .frame(width: 66)
                        } else {
                            HStack(spacing: 8) {
                                Image(systemName: item.iconName)
                                    .font(.title3)
                                    .foregroundStyle(KeplerTheme.tealAction)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.filename)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(KeplerTheme.mainInk)
                                        .lineLimit(1)
                                    Text(item.formattedSize)
                                        .font(.caption2)
                                        .foregroundStyle(KeplerTheme.secondaryInk)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                            .frame(maxWidth: 180, alignment: .leading)
                            .background(KeplerTheme.secondarySurface, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(KeplerTheme.borderSubtle, lineWidth: 1)
                            )
                        }

                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                pendingAttachments.removeAll { $0.id == item.id }
                            }
                            Haptics.light()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(.white, KeplerTheme.mainInk.opacity(0.75))
                        }
                        .offset(x: 6, y: -6)
                        .accessibilityLabel("Remove \(item.filename)")
                    }
                    .padding(.top, 6)
                    .padding(.trailing, 4)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 4)
        }
    }

    private var draftKey: String {
        if let cid = conversationId, !cid.isEmpty {
            return cid
        }
        return "ws:\(SessionCacheStore.normalizeWorkspace(workspacePath))"
    }

    private func persistLocalState() {
        appState.cache.saveMessages(
            messages,
            conversationId: conversationId,
            runId: activeRunId,
            workspacePath: workspacePath
        )
        appState.cache.saveDraft(draftText, forKey: draftKey)
    }

    private func bindConversationId(_ cid: String, runId: String? = nil) {
        guard !cid.isEmpty else { return }
        let changed = (conversationId != cid)
        conversationId = cid
        if let runId, !runId.isEmpty {
            appState.cache.promoteRun(runId: runId, toConversationId: cid, workspacePath: workspacePath)
        }
        if changed {
            persistLocalState()
        }
    }

    private func startFreshChat() {
        Haptics.light()
        persistLocalState()
        streamTask?.cancel()
        isStreaming = false
        isReconnecting = false
        conversationId = nil
        activeRunId = nil
        activeAssistantMessageId = nil
        messages = []
        pendingAttachments = []
        liveSteps = []
        showStepsDrawer = false
        currentActivity = ""
        errorBanner = nil
        lastSeq = 0
        runStartedAt = nil
        displayTitle = URL(fileURLWithPath: workspacePath).lastPathComponent
        draftText = appState.cache.draft(forKey: draftKey)
    }

    private func abbreviatePath(_ path: String) -> String {
        guard !path.isEmpty else { return "~" }
        if let home = appState.health?.homeDir, !home.isEmpty, path.hasPrefix(home) {
            let suffix = String(path.dropFirst(home.count))
            return suffix.isEmpty ? "~" : "~" + suffix
        }
        return path
    }

    private func shortModelName(_ model: String) -> String {
        model.replacingOccurrences(of: "Gemini ", with: "")
    }

    private func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func loadHistory(conversationId cid: String, showSpinner: Bool = true) async {
        if showSpinner {
            isLoadingHistory = true
        }
        defer {
            if showSpinner {
                isLoadingHistory = false
            }
        }
        do {
            let client = try appState.makeClient()
            let detail = try await client.fetchSessionDetail(conversationId: cid)
            if let ws = detail.workspace, !ws.isEmpty {
                self.workspacePath = ws
            }
            if let runningId = detail.activeRunId, !runningId.isEmpty {
                self.activeRunId = runningId
                appState.cache.recordActiveRun(runId: runningId, conversationId: cid, workspacePath: workspacePath)
            }
            let runActive = (detail.activeRunId?.isEmpty == false) || (activeRunId != nil) || isStreaming
            let cached = appState.cache.cachedMessages(conversationId: cid, runId: detail.activeRunId ?? activeRunId)
            let localBase = self.messages.isEmpty ? cached : self.messages
            self.messages = SessionCacheStore.mergeServerMessages(
                server: detail.messages,
                local: localBase,
                isRunActive: runActive
            )
            persistLocalState()
            self.errorBanner = nil
        } catch {
            self.errorBanner = error.localizedDescription
        }
    }

    private func attachToExistingRun(runId: String) async {
        guard !isStreaming else { return }
        do {
            let client = try appState.makeClient()
            let snap = try await client.fetchRun(runId: runId)
            if !snap.cwd.isEmpty { workspacePath = snap.cwd }
            if !snap.conversationId.isEmpty {
                bindConversationId(snap.conversationId, runId: runId)
            }

            guard snap.isRunning else {
                appState.cache.clearActiveRun(runId: runId, conversationId: conversationId, workspacePath: workspacePath)
                if activeRunId == runId { activeRunId = nil }
                if !snap.conversationId.isEmpty {
                    await loadHistory(conversationId: snap.conversationId, showSpinner: false)
                }
                if let prompt = snap.prompt, !prompt.isEmpty,
                   messages.last(where: { $0.isUser })?.content != prompt
                {
                    messages.append(
                        ChatMessage(
                            id: "snap-u-\(runId)",
                            role: "user",
                            content: prompt,
                            createdAt: snap.createdAt,
                            model: "",
                            attachments: snap.attachments
                        )
                    )
                }
                if !snap.text.isEmpty,
                   messages.last(where: { !$0.isUser })?.content != snap.text
                {
                    messages.append(
                        ChatMessage(
                            id: "snap-a-\(runId)",
                            role: "assistant",
                            content: snap.text,
                            createdAt: snap.finishedAt ?? snap.createdAt,
                            model: snap.model
                        )
                    )
                }
                persistLocalState()
                return
            }

            if let prompt = snap.prompt, !prompt.isEmpty,
               messages.last(where: { $0.isUser })?.content != prompt
            {
                messages.append(
                    ChatMessage(
                        id: "live-u-\(runId)",
                        role: "user",
                        content: prompt,
                        createdAt: snap.createdAt,
                        model: "",
                        attachments: snap.attachments
                    )
                )
            }

            let assistantId = "live-a-\(runId)"
            if let existingIdx = messages.firstIndex(where: { $0.id == assistantId }) {
                messages[existingIdx].content = snap.text
            } else {
                let placeholder = ChatMessage(
                    id: assistantId,
                    role: "assistant",
                    content: snap.text,
                    createdAt: snap.createdAt,
                    model: snap.model
                )
                messages.append(placeholder)
            }
            activeRunId = runId
            activeAssistantMessageId = assistantId
            lastSeq = snap.lastSeq
            liveSteps = snap.steps
            currentActivity = snap.currentActivity
            runStartedAt = Date().addingTimeInterval(-snap.elapsedSeconds)
            isStreaming = true
            appState.cache.recordActiveRun(runId: runId, conversationId: conversationId, workspacePath: workspacePath)
            persistLocalState()

            startEventStream(runId: runId, assistantId: assistantId, savedDraft: nil)
        } catch {
            // Clear stale run ID if bridge restarted or pruned the run
            appState.cache.clearActiveRun(runId: runId, conversationId: conversationId, workspacePath: workspacePath)
            if activeRunId == runId { activeRunId = nil }
            if messages.isEmpty {
                errorBanner = error.localizedDescription
            }
        }
    }

    private func appendPendingAttachment(_ att: PendingAttachment) {
        guard pendingAttachments.count < 10 else {
            errorBanner = "You can attach up to 10 files per message."
            return
        }
        withAnimation(.easeInOut(duration: 0.15)) {
            pendingAttachments.append(att)
        }
        errorBanner = nil
        Haptics.light()
    }

    private func loadSelectedPhotos(_ items: [PhotosPickerItem]) async {
        let baseStamp = Int(Date().timeIntervalSince1970)
        for (idx, item) in items.enumerated() {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { continue }
                let contentType = item.supportedContentTypes.first
                let ext = contentType?.preferredFilenameExtension ?? "jpg"
                let name = "photo-\(baseStamp)-\(idx + 1).\(ext)"
                if let prepared = AttachmentPreparer.prepareImageData(data, suggestedName: name, contentType: contentType) {
                    appendPendingAttachment(prepared)
                } else {
                    errorBanner = "Could not process one of the selected photos."
                }
            } catch {
                errorBanner = "Could not load photo: \(error.localizedDescription)"
            }
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            for url in urls {
                do {
                    let prepared = try AttachmentPreparer.prepareFile(at: url)
                    appendPendingAttachment(prepared)
                } catch {
                    errorBanner = error.localizedDescription
                }
            }
        case .failure(let error):
            errorBanner = "Could not import file: \(error.localizedDescription)"
        }
    }

    private func pasteClipboardImage() {
        guard let image = UIPasteboard.general.image else {
            errorBanner = "No image found on the clipboard."
            return
        }
        let stamp = Int(Date().timeIntervalSince1970)
        if let prepared = AttachmentPreparer.prepareImage(image, suggestedName: "clipboard-\(stamp).jpg") {
            appendPendingAttachment(prepared)
        }
    }

    private func sendMessage() {
        let trimmedPrompt = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let queuedAttachments = pendingAttachments
        guard (!trimmedPrompt.isEmpty || !queuedAttachments.isEmpty), !isStreaming, !isUploadingAttachments else {
            return
        }

        let displayPrompt = trimmedPrompt.isEmpty
            ? (queuedAttachments.count == 1 ? "Please inspect the attached file." : "Please inspect the attached files.")
            : trimmedPrompt

        Haptics.light()
        isComposerFocused = false
        let savedDraft = draftText
        draftText = ""
        pendingAttachments = []
        appState.cache.saveDraft("", forKey: draftKey)
        errorBanner = nil

        streamTask = Task {
            do {
                let client = try appState.makeClient()
                var uploaded: [UploadedAttachment] = []

                if !queuedAttachments.isEmpty {
                    isUploadingAttachments = true
                    for (idx, att) in queuedAttachments.enumerated() {
                        uploadStatusText = "Uploading \(idx + 1) of \(queuedAttachments.count): \(att.filename)..."
                        let meta = try await client.uploadAttachment(
                            filename: att.filename,
                            mimeType: att.mimeType,
                            data: att.data
                        )
                        if att.isImage, let img = UIImage(data: att.data) {
                            AttachmentImageCache.shared.store(img, forKey: meta.storedName, byteCost: att.data.count)
                        }
                        uploaded.append(meta)
                    }
                    isUploadingAttachments = false
                    uploadStatusText = ""
                }

                isStreaming = true
                isReconnecting = false
                liveSteps = []
                showStepsDrawer = false
                lastSeq = 0
                runStartedAt = Date()
                currentActivity = "Starting on Mac..."

                let userMsg = ChatMessage(
                    id: "local-u-\(UUID().uuidString)",
                    role: "user",
                    content: displayPrompt,
                    createdAt: ISO8601DateFormatter().string(from: Date()),
                    model: "",
                    attachments: uploaded.isEmpty ? nil : uploaded
                )
                let assistantId = "local-a-\(UUID().uuidString)"
                let assistantPlaceholder = ChatMessage(
                    id: assistantId,
                    role: "assistant",
                    content: "",
                    createdAt: ISO8601DateFormatter().string(from: Date()),
                    model: selectedModel
                )
                messages.append(userMsg)
                messages.append(assistantPlaceholder)
                activeAssistantMessageId = assistantId
                persistLocalState()

                do {
                    let req = StartRunRequest(
                        prompt: displayPrompt,
                        conversationId: conversationId,
                        cwd: workspacePath,
                        model: selectedModel,
                        mode: selectedMode,
                        sandbox: appState.settings.useSandbox,
                        attachments: uploaded.isEmpty ? nil : uploaded
                    )
                    let snap = try await client.startRun(request: req)
                    activeRunId = snap.runId
                    if !snap.conversationId.isEmpty {
                        bindConversationId(snap.conversationId, runId: snap.runId)
                    }
                    appState.cache.recordActiveRun(runId: snap.runId, conversationId: conversationId, workspacePath: workspacePath)
                    persistLocalState()
                    currentActivity = snap.currentActivity
                    await followRunWithAutoReconnect(runId: snap.runId, assistantId: assistantId, savedDraft: savedDraft)
                } catch {
                    messages.removeAll { $0.id == assistantId || $0.id == userMsg.id }
                    throw error
                }
            } catch {
                isUploadingAttachments = false
                uploadStatusText = ""
                if draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    draftText = savedDraft
                }
                if pendingAttachments.isEmpty && !queuedAttachments.isEmpty {
                    pendingAttachments = queuedAttachments
                }
                persistLocalState()
                errorBanner = "Could not send message. Your draft and attachments are preserved. (\(error.localizedDescription))"
                isStreaming = false
                activeRunId = nil
                activeAssistantMessageId = nil
                Haptics.warning()
            }
        }
    }

    private func startEventStream(runId: String, assistantId: String, savedDraft: String?) {
        streamTask?.cancel()
        streamTask = Task {
            await followRunWithAutoReconnect(runId: runId, assistantId: assistantId, savedDraft: savedDraft)
        }
    }

    private func recoverRun(runId: String) async {
        guard let assistantId = activeAssistantMessageId else { return }
        startEventStream(runId: runId, assistantId: assistantId, savedDraft: nil)
    }

    private func followRunWithAutoReconnect(runId: String, assistantId: String, savedDraft: String?) async {
        var attempts = 0
        let maxAttempts = 8

        while !Task.isCancelled {
            do {
                let client = try appState.makeClient()

                // On reconnect, fetch the authoritative snapshot first so we catch up instantly
                if attempts > 0 {
                    isReconnecting = true
                    currentActivity = "Reconnecting to Mac..."
                    let snap = try await client.fetchRun(runId: runId)
                    applySnapshot(snap, assistantId: assistantId)
                    isReconnecting = false
                    if !snap.isRunning {
                        finishRunUI(snapshot: snap, assistantId: assistantId, savedDraft: savedDraft)
                        await appState.refreshAll(silent: true)
                        return
                    }
                }

                var sawDone = false
                for try await event in client.streamRunEvents(runId: runId, afterSeq: lastSeq) {
                    if Task.isCancelled { return }
                    if event.seq > lastSeq {
                        lastSeq = event.seq
                    }
                    switch event {
                    case .run(_, _, let cid, let act):
                        if !cid.isEmpty { bindConversationId(cid, runId: runId) }
                        currentActivity = act
                    case .initialized(_, let cid, _, let cwd):
                        if !cwd.isEmpty { workspacePath = cwd }
                        if !cid.isEmpty { bindConversationId(cid, runId: runId) }
                        currentActivity = "Connected to Kepler"
                    case .delta(_, let text, let cid):
                        if !cid.isEmpty { bindConversationId(cid, runId: runId) }
                        currentActivity = "Streaming reply..."
                        if let idx = messages.firstIndex(where: { $0.id == assistantId }) {
                            messages[idx].content += text
                        }
                    case .activity(_, let step, let act, let cid):
                        if !cid.isEmpty { bindConversationId(cid, runId: runId) }
                        currentActivity = act
                        upsertStep(step)
                    case .status(_, _, _, let act):
                        currentActivity = act
                    case .result(_, let cid, let response, _):
                        if !cid.isEmpty { bindConversationId(cid, runId: runId) }
                        if !response.isEmpty,
                           let idx = messages.firstIndex(where: { $0.id == assistantId })
                        {
                            messages[idx].content = response
                        }
                        persistLocalState()
                    case .error(_, let msg):
                        errorBanner = msg
                    case .done(_, let cid, _):
                        if !cid.isEmpty { bindConversationId(cid, runId: runId) }
                        sawDone = true
                    }
                }

                // Verify authoritative final run state via snapshot
                let finalSnap = try await client.fetchRun(runId: runId)
                applySnapshot(finalSnap, assistantId: assistantId)
                if !finalSnap.isRunning || sawDone {
                    finishRunUI(snapshot: finalSnap, assistantId: assistantId, savedDraft: savedDraft)
                    await appState.refreshAll(silent: true)
                    return
                }

                // Stream closed early while still running -> loop and reconnect
                attempts += 1
                if attempts > maxAttempts {
                    persistLocalState()
                    errorBanner = "Lost live stream, but Kepler is still running on Mac. Pull down to refresh."
                    isStreaming = false
                    isReconnecting = false
                    return
                }
                try? await Task.sleep(for: .seconds(1.2))
            } catch {
                if Task.isCancelled { return }
                attempts += 1
                if attempts > maxAttempts {
                    persistLocalState()
                    errorBanner = "Connection interrupted (\(error.localizedDescription)). Pull down to sync."
                    isStreaming = false
                    isReconnecting = false
                    Haptics.warning()
                    return
                }
                isReconnecting = true
                currentActivity = "Reconnecting (\(attempts)/\(maxAttempts))..."
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private func applySnapshot(_ snap: RunSnapshot, assistantId: String) {
        if !snap.cwd.isEmpty { workspacePath = snap.cwd }
        if !snap.conversationId.isEmpty { bindConversationId(snap.conversationId, runId: snap.runId) }
        if snap.lastSeq > lastSeq { lastSeq = snap.lastSeq }
        if !snap.steps.isEmpty { liveSteps = snap.steps }
        currentActivity = snap.currentActivity
        if !snap.text.isEmpty, let idx = messages.firstIndex(where: { $0.id == assistantId }) {
            messages[idx].content = snap.text
        }
        if let err = snap.error, !err.isEmpty {
            errorBanner = err
        }
        persistLocalState()
    }

    private func finishRunUI(snapshot: RunSnapshot, assistantId: String, savedDraft: String?) {
        let hasText = messages.first(where: { $0.id == assistantId })?.content.isEmpty == false
        if !hasText {
            messages.removeAll { $0.id == assistantId }
            if snapshot.status == "failed",
               let savedDraft,
               draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                draftText = savedDraft
            }
        }
        appState.cache.clearActiveRun(runId: snapshot.runId, conversationId: conversationId, workspacePath: workspacePath)
        isStreaming = false
        isReconnecting = false
        activeRunId = nil
        activeAssistantMessageId = nil
        persistLocalState()
        if snapshot.status == "completed" {
            currentActivity = String(format: "Done in %.1fs", snapshot.durationSeconds)
            Haptics.success()
        } else if snapshot.status == "cancelled" {
            currentActivity = "Stopped"
        } else {
            currentActivity = "Failed"
            Haptics.warning()
        }
    }

    private func upsertStep(_ step: RunStep) {
        if let idx = liveSteps.firstIndex(where: { $0.index == step.index && $0.kind == step.kind }) {
            liveSteps[idx] = step
        } else {
            liveSteps.append(step)
        }
    }

    private func cancelStreaming() {
        Haptics.medium()
        let runToCancel = activeRunId
        streamTask?.cancel()
        appState.cache.clearActiveRun(runId: runToCancel, conversationId: conversationId, workspacePath: workspacePath)
        isStreaming = false
        isReconnecting = false
        currentActivity = "Stopped"
        activeRunId = nil
        activeAssistantMessageId = nil
        persistLocalState()
        if let runToCancel {
            Task {
                if let client = try? appState.makeClient() {
                    await client.cancelRun(runId: runToCancel)
                }
                await appState.refreshAll(silent: true)
            }
        }
    }
}

private struct MessageBubble: View {
    let message: ChatMessage
    var onPreviewImage: ((UploadedAttachment, UIImage) -> Void)? = nil

    var body: some View {
        HStack {
            if message.isUser { Spacer(minLength: 40) }

            VStack(alignment: .leading, spacing: 6) {
                if let attachments = message.attachments, !attachments.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(attachments) { att in
                            if att.isImage {
                                UploadedImageThumbnailView(
                                    attachment: att,
                                    isUserBubble: message.isUser
                                ) { img in
                                    onPreviewImage?(att, img)
                                }
                            } else {
                                HStack(spacing: 6) {
                                    Image(systemName: att.iconName)
                                        .font(.caption)
                                    Text(att.filename)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                    if !att.formattedSize.isEmpty {
                                        Text(att.formattedSize)
                                            .font(.caption2)
                                            .opacity(0.8)
                                    }
                                }
                                .foregroundStyle(message.isUser ? KeplerTheme.tealOnAction : KeplerTheme.mainInk)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    message.isUser
                                        ? Color.white.opacity(0.18)
                                        : KeplerTheme.elevatedSurface,
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                            }
                        }
                    }
                }

                if message.content.isEmpty && (message.attachments?.isEmpty ?? true) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Working on Mac...")
                            .font(.subheadline)
                            .foregroundStyle(KeplerTheme.secondaryInk)
                    }
                } else if message.isUser {
                    if !message.content.isEmpty {
                        Text(message.content)
                            .font(.body)
                            .foregroundStyle(KeplerTheme.tealOnAction)
                            .textSelection(.enabled)
                    }
                } else {
                    MarkdownMessageView(content: message.content)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                message.isUser ? KeplerTheme.tealAction : KeplerTheme.secondarySurface,
                in: RoundedRectangle(cornerRadius: 14)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(message.isUser ? Color.clear : KeplerTheme.borderSubtle, lineWidth: 1)
            )
            .contextMenu {
                Button {
                    UIPasteboard.general.string = message.content
                    Haptics.light()
                } label: {
                    Label("Copy Message", systemImage: "doc.on.doc")
                }
            }

            if !message.isUser { Spacer(minLength: 20) }
        }
    }
}
