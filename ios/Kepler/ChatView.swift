import SwiftUI
import UIKit

struct ChatView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    let launchContext: ChatLaunchContext

    @State private var hasInitialized = false
    @State private var conversationId: String?
    @State private var workspacePath: String = AppSettings.defaultWorkspacePath
    @State private var selectedModel: String = AppSettings.defaultModelName
    @State private var selectedMode: String = AppSettings.defaultExecutionMode

    @State private var messages: [ChatMessage] = []
    @State private var draftText: String = ""
    @FocusState private var isComposerFocused: Bool
    @State private var isLoadingHistory = false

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
                                    MessageBubble(message: msg)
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
        .navigationTitle(launchContext.title)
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
            conversationId = launchContext.conversationId
            workspacePath = launchContext.workspacePath
            selectedModel = appState.settings.selectedModel
            selectedMode = appState.settings.executionMode

            if let cid = launchContext.conversationId {
                await loadHistory(conversationId: cid, showSpinner: true)
            }
            if let existingRun = launchContext.activeRunId ?? activeRunId {
                await attachToExistingRun(runId: existingRun)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            if let rid = activeRunId, isStreaming {
                Task { await recoverRun(runId: rid) }
            } else if let cid = conversationId, !isStreaming {
                Task { await loadHistory(conversationId: cid, showSpinner: false) }
            }
        }
        .onDisappear {
            streamTask?.cancel()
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

    private var composerBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Message Kepler...", text: $draftText, axis: .vertical)
                .focused($isComposerFocused)
                .lineLimit(1...6)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(KeplerTheme.secondarySurface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(KeplerTheme.borderSubtle, lineWidth: 1)
                )
                .disabled(isStreaming)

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
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(
                            draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? KeplerTheme.secondaryInk.opacity(0.4)
                                : KeplerTheme.tealAction
                        )
                }
                .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send message")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(KeplerTheme.elevatedSurface)
        .overlay(alignment: .top) {
            Divider().background(KeplerTheme.borderSubtle)
        }
    }

    private func shortModelName(_ model: String) -> String {
        model.replacingOccurrences(of: "Gemini ", with: "")
    }

    private func abbreviatePath(_ path: String) -> String {
        guard !path.isEmpty else { return "~" }
        if let home = appState.health?.homeDir, !home.isEmpty, path.hasPrefix(home) {
            let suffix = String(path.dropFirst(home.count))
            return suffix.isEmpty ? "~" : "~" + suffix
        }
        return path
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
            self.messages = detail.messages
            if let ws = detail.workspace, !ws.isEmpty {
                self.workspacePath = ws
            }
            if let runningId = detail.activeRunId, !runningId.isEmpty {
                self.activeRunId = runningId
            }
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
            guard snap.isRunning else {
                if !snap.conversationId.isEmpty {
                    await loadHistory(conversationId: snap.conversationId, showSpinner: false)
                }
                return
            }

            let assistantId = "live-a-\(runId)"
            let placeholder = ChatMessage(
                id: assistantId,
                role: "assistant",
                content: snap.text,
                createdAt: snap.createdAt,
                model: snap.model
            )
            messages.append(placeholder)
            activeRunId = runId
            activeAssistantMessageId = assistantId
            if !snap.conversationId.isEmpty { conversationId = snap.conversationId }
            if !snap.cwd.isEmpty { workspacePath = snap.cwd }
            lastSeq = snap.lastSeq
            liveSteps = snap.steps
            currentActivity = snap.currentActivity
            runStartedAt = Date().addingTimeInterval(-snap.elapsedSeconds)
            isStreaming = true

            startEventStream(runId: runId, assistantId: assistantId, savedDraft: nil)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func sendMessage() {
        let prompt = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isStreaming else { return }

        Haptics.light()
        isComposerFocused = false
        let savedDraft = draftText
        draftText = ""
        errorBanner = nil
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
            content: prompt,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            model: ""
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

        streamTask = Task {
            do {
                let client = try appState.makeClient()
                let req = StartRunRequest(
                    prompt: prompt,
                    conversationId: conversationId,
                    cwd: workspacePath,
                    model: selectedModel,
                    mode: selectedMode,
                    sandbox: appState.settings.useSandbox
                )
                let snap = try await client.startRun(request: req)
                activeRunId = snap.runId
                if !snap.conversationId.isEmpty { conversationId = snap.conversationId }
                currentActivity = snap.currentActivity
                await followRunWithAutoReconnect(runId: snap.runId, assistantId: assistantId, savedDraft: savedDraft)
            } catch {
                messages.removeAll { $0.id == assistantId || $0.id == userMsg.id }
                draftText = savedDraft
                errorBanner = "Could not start run. Your draft is preserved. (\(error.localizedDescription))"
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
                        await appState.refreshAll()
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
                        if !cid.isEmpty { conversationId = cid }
                        currentActivity = act
                    case .initialized(_, let cid, _, let cwd):
                        if !cid.isEmpty { conversationId = cid }
                        if !cwd.isEmpty { workspacePath = cwd }
                        currentActivity = "Connected to Kepler"
                    case .delta(_, let text, let cid):
                        if !cid.isEmpty { conversationId = cid }
                        currentActivity = "Streaming reply..."
                        if let idx = messages.firstIndex(where: { $0.id == assistantId }) {
                            messages[idx].content += text
                        }
                    case .activity(_, let step, let act, let cid):
                        if !cid.isEmpty { conversationId = cid }
                        currentActivity = act
                        upsertStep(step)
                    case .status(_, _, _, let act):
                        currentActivity = act
                    case .result(_, let cid, let response, _):
                        if !cid.isEmpty { conversationId = cid }
                        if !response.isEmpty,
                           let idx = messages.firstIndex(where: { $0.id == assistantId })
                        {
                            messages[idx].content = response
                        }
                    case .error(_, let msg):
                        errorBanner = msg
                    case .done(_, let cid, _):
                        if !cid.isEmpty { conversationId = cid }
                        sawDone = true
                    }
                }

                // Verify authoritative final run state via snapshot
                let finalSnap = try await client.fetchRun(runId: runId)
                applySnapshot(finalSnap, assistantId: assistantId)
                if !finalSnap.isRunning || sawDone {
                    finishRunUI(snapshot: finalSnap, assistantId: assistantId, savedDraft: savedDraft)
                    await appState.refreshAll()
                    return
                }

                // Stream closed early while still running -> loop and reconnect
                attempts += 1
                if attempts > maxAttempts {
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
        if !snap.conversationId.isEmpty { conversationId = snap.conversationId }
        if !snap.cwd.isEmpty { workspacePath = snap.cwd }
        if snap.lastSeq > lastSeq { lastSeq = snap.lastSeq }
        if !snap.steps.isEmpty { liveSteps = snap.steps }
        currentActivity = snap.currentActivity
        if !snap.text.isEmpty, let idx = messages.firstIndex(where: { $0.id == assistantId }) {
            messages[idx].content = snap.text
        }
        if let err = snap.error, !err.isEmpty {
            errorBanner = err
        }
    }

    private func finishRunUI(snapshot: RunSnapshot, assistantId: String, savedDraft: String?) {
        let hasText = messages.first(where: { $0.id == assistantId })?.content.isEmpty == false
        if !hasText {
            messages.removeAll { $0.id == assistantId }
            if snapshot.status == "failed", let savedDraft {
                draftText = savedDraft
            }
        }
        isStreaming = false
        isReconnecting = false
        activeRunId = nil
        activeAssistantMessageId = nil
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
        isStreaming = false
        isReconnecting = false
        currentActivity = "Stopped"
        activeRunId = nil
        activeAssistantMessageId = nil
        if let runToCancel {
            Task {
                if let client = try? appState.makeClient() {
                    await client.cancelRun(runId: runToCancel)
                }
                await appState.refreshAll()
            }
        }
    }
}

private struct MessageBubble: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.isUser { Spacer(minLength: 40) }

            VStack(alignment: .leading, spacing: 6) {
                if message.content.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Working on Mac...")
                            .font(.subheadline)
                            .foregroundStyle(KeplerTheme.secondaryInk)
                    }
                } else if message.isUser {
                    Text(message.content)
                        .font(.body)
                        .foregroundStyle(KeplerTheme.tealOnAction)
                        .textSelection(.enabled)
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
