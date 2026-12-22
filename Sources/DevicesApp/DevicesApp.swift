import DevicesVideo
import AppKit
import DevicesCore
import Metal
import SwiftUI
import UniformTypeIdentifiers

@main
struct DevicesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("Devices") {
            Workspace(recordings: delegate.recordings)
                .frame(minWidth: 720, minHeight: 560)
        }
        .defaultSize(width: 960, height: 740)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let recordings = WorkspaceRecordings()

    func applicationWillTerminate(_ notification: Notification) {
        recordings.stopAll()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if Bundle.main.object(forInfoDictionaryKey: "DevicesE2EBackground") as? Bool != true {
            NSApp.activate()
        }
    }
}

private struct Workspace: View {
    let recordings: WorkspaceRecordings

    @State private var inventory: Inventory?
    @State private var sessions: [SessionSnapshot]?
    @State private var selectedSessionID: DeviceSession.ID?
    @State private var startingSessions: Set<DeviceSession.ID> = []
    @State private var sessionIssue: String?
    @State private var inventoryRefreshInProgress = false

    private var selectedSession: SessionSnapshot? {
        sessions?.first { $0.id == selectedSessionID }
    }

    private var isStarting: Bool {
        inventory?.devices.contains { $0.state == "Booting" } == true
            || !startingSessions.isEmpty
    }

    private var issues: [String] {
        (inventory?.issues ?? []) + (sessionIssue.map { [$0] } ?? [])
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("セッション")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .padding(16)

                List(selection: $selectedSessionID) {
                    ForEach(sessions ?? []) { snapshot in
                        let session = snapshot.session
                        HStack(spacing: 4) {
                            Text(session.name)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            SessionPlatformIcons(members: session.members)
                        }
                        .tag(session.id)
                        .accessibilityIdentifier("session-\(session.id.uuidString)")
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)

                if !issues.isEmpty {
                    DisclosureGroup("検出時のメッセージ") {
                        ForEach(issues, id: \.self) { issue in
                            Text(issue)
                                .font(.caption)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(12)
                }
            }
            .frame(width: 224)
            .background(.thinMaterial)

            Divider()
            if let selectedSession, let inventory {
                SessionCanvas(session: selectedSession.session, assignment: selectedSession.assignment,
                              leaseTitle: selectedSession.leaseTitle,
                              inventory: inventory, isStarting: startingSessions.contains(selectedSession.id),
                              recordings: recordings,
                              refresh: refreshInventory)
                    .id(selectedSession.id)
            } else if inventory == nil || sessions == nil {
                ProgressView("セッションを読み込み中")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sessions?.isEmpty == true {
                ContentUnavailableView(
                    "セッションがありません", systemImage: "rectangle.grid.2x2",
                    description: Text("CLI の devices session start で対象端末を指定してください。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("セッションを選択", systemImage: "rectangle.grid.2x2")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .alert("録画を完了できませんでした", isPresented: Binding(
            get: { recordings.error != nil },
            set: { if !$0 { recordings.error = nil } }
        )) {
            Button("閉じる", role: .cancel) {}
        } message: {
            Text(recordings.error ?? "")
        }
        .task {
            while !Task.isCancelled {
                await refreshInventory()
                try? await Task.sleep(for: .seconds(isStarting ? 0.5 : 2))
            }
        }
        .task {
            for await _ in DeviceSessions.changes() {
                await refreshSessions()
            }
        }
    }

    private func refreshInventory() async {
        guard !inventoryRefreshInProgress else { return }
        inventoryRefreshInProgress = true
        defer { inventoryRefreshInProgress = false }
        let result = await Task.detached { Devices.inventory(reuseAndroidReadiness: true) }.value
        guard !Task.isCancelled else { return }
        if inventory != result { inventory = result }
        refreshStartingSessions()
    }

    private func refreshSessions() async {
        do {
            let updated = try await Task.detached(priority: .utility) {
                var sessions = try DeviceSessions.list()
                if let fixtures = Bundle.main.object(forInfoDictionaryKey: "DevicesFixtureIDs") as? [String] {
                    let ids = Set(fixtures)
                    sessions = sessions.filter { $0.members.allSatisfy { ids.contains($0.id) } }
                }
                return sessions.compactMap(SessionSnapshot.init)
            }.value
            guard !Task.isCancelled else { return }
            if sessions != updated {
                let openIDs = Set(updated.map(\.id))
                for snapshot in sessions ?? [] where !openIDs.contains(snapshot.id) {
                    for member in snapshot.session.members { recordings.stop(member.id) }
                }
                sessions = updated
            }
            refreshStartingSessions()
            sessionIssue = nil
            if selectedSession == nil {
                selectedSessionID = (updated.first { $0.session.isInUse } ?? updated.first)?.id
            }
        } catch {
            guard !Task.isCancelled else { return }
            if sessions == nil { sessions = [] }
            sessionIssue = error.localizedDescription
        }
    }

    private func refreshStartingSessions() {
        let current = Set((sessions ?? []).filter { $0.session.isStarting(in: inventory) }.map(\.id))
        if startingSessions != current { startingSessions = current }
    }
}

private struct SessionSnapshot: Equatable, Identifiable, Sendable {
    let session: DeviceSession
    let assignment: DeviceSession.Assignment
    let leaseTitle: String?

    var id: DeviceSession.ID { session.id }

    init?(_ session: DeviceSession) {
        guard session.preboot == nil, let assignment = session.assignment else { return nil }
        self.session = session
        self.assignment = assignment
        if session.hasE2ECommand == true {
            leaseTitle = "E2E 実行中"
        } else if session.hasAgentCommand == true {
            leaseTitle = "エージェント使用中"
        } else if session.leaseUntil != nil && !session.isInUse {
            leaseTitle = "利用期限切れ"
        } else {
            leaseTitle = nil
        }
    }
}

private struct SessionCanvas: View {
    let session: DeviceSession
    let assignment: DeviceSession.Assignment
    let leaseTitle: String?
    let inventory: Inventory
    let isStarting: Bool
    let recordings: WorkspaceRecordings
    let refresh: () async -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(session.name)
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let leaseTitle {
                    Label(leaseTitle, systemImage: session.hasE2ECommand == true
                          ? "lock.fill" : session.hasAgentCommand == true ? "person.fill" : "person")
                        .font(.caption)
                        .fixedSize()
                        .accessibilityIdentifier("session-usage")
                }
            }
            .padding(12)
            if case .failed(let errors) = session.startup {
                Text(errors.joined(separator: "\n"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            }
            switch assignment {
            case .iOS(let member), .android(let member):
                preview(member, asTile: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .pair(let ios, let android):
                HStack(spacing: 8) {
                    tile(ios)
                    tile(android)
                }
                .padding(12)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("session-canvas")
    }

    private func tile(_ member: GroupMember) -> some View {
        preview(member, asTile: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .clipShape(.rect(cornerRadius: 12))
    }

    @ViewBuilder
    private func preview(_ member: GroupMember, asTile: Bool) -> some View {
        if let device = inventory.devices.first(where: member.matches) {
            DeviceWorkspace(device: device, sessionID: session.id, isE2ELocked: session.hasE2ECommand == true,
                            recordings: recordings,
                            refresh: refresh, isGroupTile: asTile)
                .id(device.id)
        } else if isStarting {
            ProgressView("起動中")
                .accessibilityLabel("\(member.name)、起動中")
        } else {
            Label("未検出", systemImage: "iphone.slash")
                .foregroundStyle(.secondary)
                .accessibilityLabel("\(member.name)、未検出")
        }
    }
}

private extension DeviceSession {
    func isStarting(in inventory: Inventory?) -> Bool {
        guard Date.now.timeIntervalSince(createdAt) < 120 else { return false }
        switch startup {
        case .requesting: return true
        case .failed: return false
        case .submitted:
            return members.contains { member in
                inventory?.devices.contains { member.matches($0) && ($0.isReady || $0.state == "Paused") } != true
            }
        }
    }
}

private struct DeviceWorkspace: View {
    let device: Device
    let sessionID: UUID
    let isE2ELocked: Bool
    let recordings: WorkspaceRecordings
    let refresh: () async -> Void
    var isGroupTile = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var preview = Preview.waiting
    @State private var androidDisplay: AndroidPreview?
    @State private var androidVisible = false
    @State private var androidUse: AndroidUse?
    @State private var text = ""
    @State private var showsTextEntry = false
    @FocusState private var textEntryFocused: Bool
    @State private var busy = false
    @State private var starting = false
    @State private var previewInput: PreviewInput?
    @GestureState private var touching = false
    @State private var failure: String?
    @State private var showError = false
    @State private var diagnostics: InputDiagnostics?
    @State private var showsDiagnostics = false

    private var previewReady: Bool {
        device.isReady && (device.platform == .simulator || (androidVisible && androidUse != nil))
    }

    private var recording: WorkspaceRecordings.State? { recordings.active[device.id] }
    private var isRecording: Bool { recording?.canStop == true }
    private var recordingTitle: String { recording?.title ?? "録画を開始" }
    private var recordingDisabled: Bool { recording != nil && !isRecording }

    var body: some View {
        screen
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(previewBackground)
            .background {
                if device.platform == .android {
                    AndroidWindowVisibility { androidVisible = $0 }
                }
            }
            .task(id: androidVisible ? device : nil) { await holdVisibleAndroid() }
            .task(id: previewReady) { await watchAndroidDisplay() }
            .task(id: PreviewTarget(ready: previewReady, androidDisplay: androidDisplay)) {
                await updatePreview()
            }
            .task(id: PreviewTarget(ready: previewReady && !isE2ELocked, androidDisplay: androidDisplay)) {
                guard previewReady, !isE2ELocked, device.platform == .simulator || androidDisplay != nil else { return }
                let input = PreviewInput()
                previewInput = input
                defer {
                    input.close()
                    if previewInput === input { previewInput = nil }
                }
                await PreviewInput.forward(input.stream, to: device,
                                           androidRotation: androidDisplay?.display.consoleRotation,
                                           sessionID: sessionID) { present($0) }
            }
            .onChange(of: isE2ELocked) { _, locked in
                if locked {
                    showsTextEntry = false
                    showsDiagnostics = false
                    previewInput?.close()
                }
            }
            .onChange(of: touching) { _, active in
                if !active { previewInput?.lift() }
            }
            .alert("操作を完了できませんでした", isPresented: $showError) {
                Button("閉じる", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
            .alert("入力の診断", isPresented: $showsDiagnostics, presenting: diagnostics) { result in
                if result.canRecoverDisplay {
                    Button("画面を復旧") { recoverDisplay() }
                }
                Button("閉じる", role: .cancel) {}
            } message: { result in
                Text(result.summary)
            }
    }

    private var previewBackground: LinearGradient {
        let colors = colorScheme == .dark
            ? [Color(red: 0.17, green: 0.19, blue: 0.23), Color(red: 0.10, green: 0.11, blue: 0.14)]
            : [Color(red: 0.88, green: 0.91, blue: 0.95), Color(red: 0.96, green: 0.97, blue: 0.99)]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var floatingControls: some View {
        Group {
            if !isE2ELocked {
                if #available(macOS 26, *) {
                    GlassEffectContainer(spacing: controlButtonSpacing) {
                        floatingControlStack
                    }
                } else {
                    floatingControlStack
                }
            }
        }
        .frame(width: isE2ELocked ? 0 : controlRailWidth)
    }

    private var floatingControlStack: some View {
        VStack(spacing: controlButtonSpacing) {
            if device.canBoot && !device.isReady && device.state == "Shutdown" {
                floatingButton("起動", symbol: "power", prominent: true, action: boot)
                    .disabled(busy)
            }
            if device.isReady {
                if Devices.inputAvailable(device) {
                    floatingButton("ホーム画面に戻る", symbol: "house", action: goHome)
                        .accessibilityIdentifier("home-\(device.id)")
                        .disabled(busy)
                    floatingButton("端末にテキストを入力", symbol: "keyboard") {
                        guard !DeviceSessions.isE2ERunning(sessionID) else { return }
                        showsTextEntry.toggle()
                    }
                    .accessibilityIdentifier("keyboard-\(device.id)")
                    .disabled(busy)
                    .popover(isPresented: $showsTextEntry, arrowEdge: .leading) {
                        textEntry
                    }
                }
                floatingButton("外観を切り替え", symbol: "circle.lefthalf.filled", action: toggleAppearance)
                    .accessibilityIdentifier("appearance-\(device.id)")
                    .disabled(busy)
                floatingButton("PNG を保存", symbol: "camera", action: save)
                    .accessibilityIdentifier("png-\(device.id)")
                    .disabled(busy)
                    .padding(.top, controlGroupSpacing)
                floatingButton(recordingTitle,
                               symbol: isRecording ? "stop.circle.fill" : "record.circle",
                               tint: isRecording ? .red : .primary) {
                    guard !DeviceSessions.isE2ERunning(sessionID) else { return }
                    recordings.toggle(device)
                }
                .accessibilityIdentifier("recording-\(device.id)")
                .disabled(recordingDisabled)
                floatingButton("入力の診断", symbol: "stethoscope", action: diagnose)
                    .accessibilityIdentifier("diagnose-\(device.id)")
                    .disabled(busy)
            }
        }
    }

    private func floatingButton(
        _ title: String, symbol: String, prominent: Bool = false,
        tint: Color = .primary, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(prominent ? Color.white : tint)
                    .frame(width: 16, height: 32)
            }
            .labelStyle(.iconOnly)
        }
        .buttonStyle(FloatingCapsuleButtonStyle(prominent: prominent))
        .help(title)
    }

    private var textEntry: some View {
        HStack(spacing: 8) {
            TextField("端末に入力するテキスト", text: $text)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("device-text")
                .focused($textEntryFocused)
                .onSubmit(sendText)
                .frame(width: 210)
            floatingButton("入力", symbol: "paperplane", prominent: true, action: sendText)
                .disabled(text.isEmpty || busy)
        }
        .padding(10)
        .onAppear { textEntryFocused = true }
    }

    private let controlRailWidth: CGFloat = 48
    private let controlRailGap: CGFloat = 12
    private let controlButtonSpacing: CGFloat = 8
    private let controlGroupSpacing: CGFloat = 6

    @ViewBuilder
    private var screen: some View {
        switch preview {
        case .native(let mailbox, let pixelSize):
            display(pixelSize: pixelSize) {
                SurfaceCanvas(mailbox: mailbox, probe: PreviewFrameProbe.make(deviceID: device.id, isGroupTile: isGroupTile))
            }
        case .android(let source, let pixelSize):
            display(pixelSize: pixelSize) {
                AndroidCanvas(source: source)
            }
        case .frame(let image):
            let bitmap = image.representations.first
            let pixels = bitmap.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? image.size
            display(pixelSize: pixels) {
                Image(nsImage: image).resizable()
            }
        case .waiting where starting || device.state == "Booting":
            floatingPlaceholder {
                ProgressView("起動中")
            }
        case .waiting where !device.isReady:
            HStack(spacing: controlRailGap) {
                Image(systemName: "iphone.slash")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(device.statusTitle)
                    .help(device.statusTitle)
                if device.platform == .simulator {
                    floatingControls
                }
            }
        case .waiting:
            floatingPlaceholder {
                ProgressView("画面を取得中").labelsHidden()
            }
        case .unavailable(let message):
            floatingPlaceholder {
                ContentUnavailableView("画面を取得できません", systemImage: "display.trianglebadge.exclamation",
                                       description: Text(message))
                    .padding()
            }
        }
    }

    private func floatingPlaceholder<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .trailing) {
                floatingControls.padding(.trailing, 16)
            }
    }

    @ViewBuilder
    private var touchSurface: some View {
        let surface = Rectangle().fill(.clear).contentShape(Rectangle())
        if #available(macOS 15, *) {
            surface.allowsWindowActivationEvents()
        } else {
            surface
        }
    }

    private func display<Content: View>(
        pixelSize: CGSize, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        GeometryReader { geometry in
            let bezelWidth: CGFloat = isGroupTile ? 3 : 6
            let railSpace = isE2ELocked ? 0 : controlRailWidth + controlRailGap
            let availableWidth = geometry.size.width - railSpace
            let scale = max(0, min(
                (availableWidth - 2 * bezelWidth) / pixelSize.width,
                (geometry.size.height - 2 * bezelWidth) / pixelSize.height
            ))
            let size = CGSize(width: pixelSize.width * scale, height: pixelSize.height * scale)
            let displayHalfWidth = size.width / 2 + bezelWidth
            let centerX = min(geometry.size.width / 2, availableWidth - displayHalfWidth)
            let centerY = geometry.size.height / 2
            let displayCorners: CGFloat = isGroupTile ? 12 : 20
            content()
                .frame(width: size.width, height: size.height)
                .allowsHitTesting(false)
                .clipShape(.rect(cornerRadius: displayCorners))
                .overlay {
                    if !isE2ELocked {
                        touchSurface
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .updating($touching) { _, active, _ in active = true }
                                    .onChanged { gesture in
                                        updateTouch(gesture, in: size, pixelSize: pixelSize)
                                    }
                                    .onEnded { gesture in
                                        updateTouch(gesture, in: size, pixelSize: pixelSize)
                                        previewInput?.lift()
                                    }
                            )
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(device.name)の画面、\(preview.status ?? device.statusTitle)")
                .accessibilityIdentifier("preview-\(device.id)")
                .padding(bezelWidth)
                .background {
                    PreviewBezel(cornerRadius: displayCorners + bezelWidth)
                }
                .position(x: centerX, y: centerY)
            floatingControls
                .position(x: centerX + displayHalfWidth + controlRailGap + controlRailWidth / 2, y: centerY)
        }
        .padding(12)
    }

    private func boot() {
        guard !busy else { return }
        starting = true
        perform {
            try Devices.boot(device, wait: false)
        } completion: {
            await refresh()
            starting = false
        }
    }

    private func goHome() {
        perform { try Devices.home(device) }
    }

    private func previewSimulator() async throws {
        let mailbox = SurfaceMailbox()
        let (sizes, updates) = AsyncStream<CGSize>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let capture = try SimulatorFrames.open(device) { surface in
            if let dimensions = mailbox.offer(surface) { updates.yield(dimensions) }
        }
        defer {
            capture.close()
            updates.finish()
        }
        for await size in sizes {
            preview = .native(mailbox, size)
        }
    }

    private func holdVisibleAndroid() async {
        guard androidVisible, device.platform == .android else { return }
        do {
            let use = try await Task.detached {
                try Devices.beginAndroidUse(device, sessionID: sessionID)
            }.value
            guard !Task.isCancelled else { return }
            androidUse = use
            defer {
                if androidUse === use {
                    androidUse = nil
                    androidDisplay = nil
                }
            }
            if !device.isReady { await refresh() }
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        } catch {
            if !Task.isCancelled { present(error.localizedDescription) }
        }
    }

    private func watchAndroidDisplay() async {
        guard device.platform == .android, previewReady, let use = androidUse, let adb = Devices.androidExecutable else { return }
        defer { withExtendedLifetime(use) {} }
        let target = device
        while !Task.isCancelled {
            let current = await Task.detached { () -> AndroidPreview? in
                guard let start = try? Devices.androidStartMicros(target),
                      let display = try? AndroidFrames.display(serial: target.identifier, executable: adb) else { return nil }
                return AndroidPreview(display: display, startedAt: start)
            }.value
            guard !Task.isCancelled else { return }
            if current != androidDisplay { androidDisplay = current }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private func updatePreview() async {
        preview = .waiting
        guard previewReady else { return }
        let use = androidUse
        defer { withExtendedLifetime(use) {} }
        let target = device

        if device.platform == .simulator && MTLCreateSystemDefaultDevice() != nil {
            do {
                try await previewSimulator()
                return
            } catch {
                guard !Task.isCancelled else { return }
            }
        }

        if device.platform == .android, let adb = Devices.androidExecutable,
           let androidDisplay {
            let source = AndroidImageSurface(probe: PreviewFrameProbe.make(deviceID: device.id, isGroupTile: isGroupTile))
            let direct = AndroidScreenStream.frames(serial: target.identifier, display: androidDisplay.display,
                                                    startedAt: androidDisplay.startedAt)
            for await frame in direct {
                guard !Task.isCancelled else { return }
                if let size = source.draw(frame) { preview = .android(source, size) }
            }
            guard !Task.isCancelled else { return }
            let shared = AndroidSharedVideo.frames(serial: target.identifier, display: androidDisplay.display,
                                                   startedAt: androidDisplay.startedAt)
            for await frame in shared {
                guard !Task.isCancelled else { return }
                if let size = source.draw(frame) { preview = .android(source, size) }
            }
            var consecutiveFailures = 0
            while !Task.isCancelled {
                do {
                    let target = try Devices.operationTarget(device.id)
                    let frames = try AndroidFrames.open(
                        serial: target.identifier, executable: adb, displaySize: androidDisplay.display.size,
                        maximumLongEdge: isGroupTile ? AndroidFrames.groupLongEdge : AndroidFrames.singleLongEdge
                    )
                    for try await frame in frames {
                        guard !Task.isCancelled else { return }
                        consecutiveFailures = 0
                        if let size = source.draw(frame) { preview = .android(source, size) }
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                } catch {
                    guard !Task.isCancelled else { return }
                    consecutiveFailures += 1
                    if consecutiveFailures == 5 { break }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            guard !Task.isCancelled else { return }
        }

        while !Task.isCancelled {
            do {
                let data = try await Task.detached { try Devices.screenshot(target) }.value
                guard !Task.isCancelled else { return }
                if let image = NSImage(data: data) { preview = .frame(image) }
            } catch {
                guard !Task.isCancelled else { return }
                preview = .unavailable(error.localizedDescription)
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func updateTouch(_ gesture: DragGesture.Value, in size: CGSize, pixelSize: CGSize) {
        guard !DeviceSessions.isE2ERunning(sessionID) else {
            previewInput?.lift()
            return
        }
        guard let target = PreviewInput.targetSize(
            for: device.platform, frame: pixelSize, display: androidDisplay?.display.size
        ) else { return }
        previewInput?.update(start: gesture.startLocation, location: gesture.location, in: size, target: target)
    }

    private func sendText() {
        guard !text.isEmpty, !busy else { return }
        let submitted = text
        perform {
            try Devices.type(device, text: submitted)
        } completion: {
            if text == submitted { text = "" }
        }
    }

    private func toggleAppearance() {
        perform { try Devices.toggleAppearance(device) }
    }

    private func save() {
        chooseDestination(filename: "screenshot.png", type: .png) { destination in
            perform {
                try Devices.screenshot(device).write(to: destination, options: .atomic)
            }
        }
    }

    private func diagnose() {
        guard !busy, !DeviceSessions.isE2ERunning(sessionID) else { return }
        busy = true
        Task {
            diagnostics = await Task.detached { Devices.diagnose(device) }.value
            busy = false
            if !DeviceSessions.isE2ERunning(sessionID) { showsDiagnostics = true }
        }
    }

    private func recoverDisplay() {
        guard !busy, !isE2ELocked else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await Task.detached { try DeviceSessions.recoverDisplay(sessionID) }.value
            } catch {
                present(error.localizedDescription)
            }
        }
    }

    private func chooseDestination(filename: String, type: UTType, save: @escaping (URL) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename
        panel.allowedContentTypes = [type]
        panel.begin { result in
            if result == .OK, let destination = panel.url { save(destination) }
        }
    }

    private func perform(
        _ operation: @escaping @Sendable () throws -> Void,
        completion: @escaping () async -> Void = {}
    ) {
        guard !busy else { return }
        guard !DeviceSessions.isE2ERunning(sessionID) else {
            starting = false
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                let didRun = try await Task.detached {
                    guard let lease = try DeviceSessions.acquireManualInput(sessionID) else { return false }
                    let use = try Devices.beginAndroidUse(device, sessionID: sessionID)
                    defer { withExtendedLifetime(use) {} }
                    try withExtendedLifetime(lease, operation)
                    return true
                }.value
                guard didRun else {
                    starting = false
                    return
                }
                await completion()
            } catch {
                starting = false
                present(error.localizedDescription)
            }
        }
    }

    private func present(_ message: String) {
        failure = message
        showError = true
    }
}

private struct PreviewBezel: View {
    let cornerRadius: CGFloat

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: cornerRadius)
        outline
            .fill(Color(white: 0.045))
            .overlay {
                outline.strokeBorder(
                    LinearGradient(
                        colors: [Color(red: 0.62, green: 0.69, blue: 0.79), Color(white: 0.24), Color(white: 0.10)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 2
                )
            }
            .shadow(color: .black.opacity(0.32), radius: 18, y: 8)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

private struct AndroidPreview: Equatable, Sendable {
    let display: AndroidFrames.Display
    let startedAt: UInt64
}

private struct PreviewTarget: Equatable {
    let ready: Bool
    let androidDisplay: AndroidPreview?
}

private enum Preview {
    case waiting
    case native(SurfaceMailbox, CGSize)
    case android(AndroidImageSurface, CGSize)
    case frame(NSImage)
    case unavailable(String)

    var status: String? {
        switch self {
        case .waiting: nil
        case .native: "GPU ライブ映像"
        case .android(_, let size): "ライブ映像  \(Int(size.width)) × \(Int(size.height))"
        case .frame: "画面を定期取得"
        case .unavailable: "画面取得エラー"
        }
    }
}

private extension Device {
    var statusTitle: String {
        if isReady { return platform == .simulator ? "起動済み" : "接続済み" }
        switch state {
        case "Shutdown": return "停止中"
        case "Paused": return "一時停止中"
        case "Booting": return "起動中"
        case "unauthorized": return "USB デバッグの許可待ち"
        case "offline", "disconnected", "unavailable": return "未接続"
        default: return state
        }
    }
}

private struct AndroidWindowVisibility: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: Observer, context: Context) {
        view.onChange = onChange
    }

    final class Observer: NSView {
        var onChange: ((Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window {
                for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                             NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification] {
                    center.addObserver(self, selector: #selector(visibilityChanged(_:)), name: name, object: window)
                }
                for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                    center.addObserver(self, selector: #selector(visibilityChanged(_:)), name: name, object: NSApp)
                }
            }
            DispatchQueue.main.async { [weak self] in self?.publish() }
        }

        @objc private func visibilityChanged(_ notification: Notification) {
            if notification.name == NSWindow.willCloseNotification {
                onChange?(false)
            } else {
                publish()
            }
        }

        private func publish() {
            onChange?(window.map {
                $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) && !NSApp.isHidden
            } ?? false)
        }
    }
}
