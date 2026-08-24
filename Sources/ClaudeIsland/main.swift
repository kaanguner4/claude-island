import AppKit
import SwiftUI
import QuartzCore
import ApplicationServices

// Claude Island v0.9.0
// Native SwiftUI / AppKit overlay for Claude Code hooks.

// MARK: - Models

enum IslandState: String {
    case notification
    case permission
    case question
    case working
    case completed
    case waiting
    case error

    var accent: Color {
        switch self {
        case .completed: return Color(red: 0.36, green: 0.79, blue: 0.46)
        case .error: return Color(red: 0.96, green: 0.30, blue: 0.25)
        case .waiting, .working: return Color(red: 0.95, green: 0.48, blue: 0.26)
        default: return Color(red: 0.90, green: 0.43, blue: 0.28)
        }
    }

    var soundName: NSSound.Name? {
        switch self {
        case .completed: return NSSound.Name("Glass")
        case .error: return NSSound.Name("Basso")
        case .waiting, .working: return NSSound.Name("Pop")
        case .permission, .question: return NSSound.Name("Ping")
        case .notification: return NSSound.Name("Pop")
        }
    }

    var autoDismissDelay: TimeInterval? {
        switch self {
        case .completed, .error, .notification, .working, .waiting: return 10.0
        case .permission, .question: return nil
        }
    }
}

struct QuestionPayload: Codable {
    struct Question: Codable {
        struct Option: Codable {
            let label: String
            let description: String?
        }
        let question: String
        let header: String?
        let options: [Option]
        let multiSelect: Bool?
    }
    let questions: [Question]
}

final class QuestionModel: ObservableObject {
    let payload: QuestionPayload
    @Published var index = 0
    @Published var selections: [Int: Set<String>] = [:]

    init(payload: QuestionPayload) { self.payload = payload }

    var current: QuestionPayload.Question? {
        guard payload.questions.indices.contains(index) else { return nil }
        return payload.questions[index]
    }

    var isLast: Bool { index >= payload.questions.count - 1 }
    var hasSelection: Bool { !(selections[index] ?? []).isEmpty }

    func toggle(_ label: String) {
        guard let question = current else { return }
        if question.multiSelect == true {
            var set = selections[index] ?? []
            if set.contains(label) {
                set.remove(label)
            } else {
                set.insert(label)
            }
            selections[index] = set
        } else {
            selections[index] = [label]
        }
    }

    func isSelected(_ label: String) -> Bool { selections[index]?.contains(label) == true }
    func advance() { if !isLast { index += 1 } }

    func answers() -> [String: String] {
        var result: [String: String] = [:]
        for (i, question) in payload.questions.enumerated() {
            let selected = selections[i] ?? []
            let ordered = question.options.map(\.label).filter { selected.contains($0) }
            result[question.question] = ordered.joined(separator: ", ")
        }
        return result
    }
}

// MARK: - Presentation

final class IslandPresentationModel: ObservableObject {
    @Published var expanded = false
}

// MARK: - Update checking (macOS only — this whole file already imports AppKit,
// which doesn't exist on other platforms, so there's nothing extra to gate here)

let claudeIslandVersion = "0.9.0"

struct UpdateInfo: Codable {
    var lastCheckedAt: TimeInterval
    var latestVersion: String?
    var latestURL: String?
}

// Claude Island has no persistent background process — each Claude Code hook
// event spawns a brand-new, short-lived `claude-island` process that shows one
// card and exits. So "checking periodically" really means "checking, at most
// once every few hours, from whichever invocation happens to be due" and
// caching the result to disk for the *next* invocation to read. This keeps
// every single hook-triggered launch fast: the network call is fire-and-forget
// and never blocks the overlay from appearing.
enum UpdateChecker {
    // Fill these in once the project lives at a real GitHub repo, then rebuild
    // (`./install.sh`) so the compiled binary points at the right place.
    static let repoOwner = "kaanguner4"
    static let repoName = "claude-island"

    static let checkInterval: TimeInterval = 12 * 60 * 60
    private static let requestTimeout: TimeInterval = 3.0

    private static var stateFile: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude-island")
            .appendingPathComponent("update-check.json")
    }

    // Best-effort, non-blocking. Safe to call on every launch: it no-ops
    // instantly unless the throttle window has actually elapsed.
    static func checkInBackgroundIfDue() {
        guard shouldCheckNow() else { return }
        performCheck { _ in }
    }

    // Bypasses the throttle and waits for a result — used by the
    // `claude-island --check-update` CLI flag, where the person explicitly
    // asked for a fresh answer right now.
    static func checkNowSynchronously() {
        let semaphore = DispatchSemaphore(value: 0)
        var line = "claude-island \(claudeIslandVersion) — couldn't reach GitHub to check for updates."
        performCheck(timeout: 6.0) { info in
            defer { semaphore.signal() }
            guard let latest = info?.latestVersion else { return }
            if isNewer(latest, than: claudeIslandVersion) {
                let url = info?.latestURL ?? "https://github.com/\(repoOwner)/\(repoName)/releases"
                line = """
                claude-island \(claudeIslandVersion) — a newer version (\(latest)) is available.
                \(url)
                Update with: cd <your claude-island checkout> && git pull && ./install.sh
                """
            } else {
                line = "claude-island \(claudeIslandVersion) — you're up to date."
            }
        }
        _ = semaphore.wait(timeout: .now() + 8.0)
        print(line)
    }

    // Cached result from the most recent background check, if it found a
    // version newer than the one currently running. nil means either no
    // check has completed yet or we're already current.
    static func cachedUpdate() -> UpdateInfo? {
        guard let info = load(), let latest = info.latestVersion, isNewer(latest, than: claudeIslandVersion) else { return nil }
        return info
    }

    private static func shouldCheckNow() -> Bool {
        guard let info = load() else { return true }
        return Date().timeIntervalSince1970 - info.lastCheckedAt > checkInterval
    }

    private static func performCheck(timeout: TimeInterval = requestTimeout, completion: @escaping (UpdateInfo?) -> Void) {
        guard let url = URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest") else {
            completion(nil)
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        URLSession.shared.dataTask(with: request) { data, _, _ in
            // Persist the attempt either way, so a flaky network doesn't make
            // us hammer the API on every single hook event.
            var info = load() ?? UpdateInfo(lastCheckedAt: 0, latestVersion: nil, latestURL: nil)
            info.lastCheckedAt = Date().timeIntervalSince1970
            if let data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let tag = json["tag_name"] as? String {
                info.latestVersion = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                info.latestURL = json["html_url"] as? String
            }
            save(info)
            completion(info)
        }.resume()
    }

    private static func load() -> UpdateInfo? {
        guard let data = try? Data(contentsOf: stateFile) else { return nil }
        return try? JSONDecoder().decode(UpdateInfo.self, from: data)
    }

    private static func save(_ info: UpdateInfo) {
        guard let data = try? JSONEncoder().encode(info) else { return }
        try? FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: stateFile)
    }

    // Dotted-integer comparison ("0.9.0" style GitHub tags). Missing
    // components count as 0, so "0.9" > "0.8.2" compares correctly.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").compactMap { Int($0) }
        let pb = b.split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

// MARK: - App Controller

final class OverlayController: NSObject, NSApplicationDelegate {
    private var panel: NSPanel?
    private var decisionFile: String?
    private var state: IslandState = .notification
    private var questionModel: QuestionModel?
    private let presentation = IslandPresentationModel()
    private var title = ""
    private var message = ""
    private var tool: String?
    private var project: String?
    private var session: String?
    private var fileLabel: String?
    private var parentPid: pid_t?
    private var parentWatchTimer: Timer?
    private var claudeVisibilityTimer: Timer?
    private var forceShow = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments

        // `claude-island --check-update`: a synchronous, throttle-bypassing
        // check meant to be run by hand or from a cron/launchd job, not by a
        // Claude Code hook. Prints a one-line result and exits.
        if args.contains("--check-update") {
            UpdateChecker.checkNowSynchronously()
            NSApp.terminate(nil)
            return
        }

        // Lightweight cross-process control used by Claude hooks. A PostToolUse
        // event can dismiss an already-visible Island when the user answered
        // Claude directly in VS Code instead of using the Island.
        if args.contains("--dismiss-active") {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.claudeisland.dismiss"),
                object: nil
            )
            NSApp.terminate(nil)
            return
        }
        state = IslandState(rawValue: argument("--state", in: args) ?? "notification") ?? .notification
        decisionFile = argument("--decision-file", in: args)
        title = argument("--title", in: args) ?? defaultTitle(for: state)
        message = argument("--message", in: args) ?? defaultMessage(for: state)
        tool = argument("--tool", in: args)
        project = argument("--project", in: args).flatMap { $0.isEmpty ? nil : $0 }
        session = argument("--session", in: args).flatMap { $0.isEmpty ? nil : $0 }
        fileLabel = argument("--file", in: args).flatMap { $0.isEmpty ? nil : $0 }
        if let rawParent = argument("--parent-pid", in: args), let value = Int32(rawParent), value > 1 {
            parentPid = value
        }

        // Fire-and-forget: never delays showing the overlay. Only actually
        // hits the network if the throttle window has elapsed.
        UpdateChecker.checkInBackgroundIfDue()

        if state == .question,
           let payloadPath = argument("--payload-file", in: args),
           let data = try? Data(contentsOf: URL(fileURLWithPath: payloadPath)),
           let payload = try? JSONDecoder().decode(QuestionPayload.self, from: data),
           !payload.questions.isEmpty {
            questionModel = QuestionModel(payload: payload)
        }

        forceShow = args.contains("--force-show") || ProcessInfo.processInfo.environment["CLAUDE_ISLAND_FORCE_SHOW"] == "1"
        let suppressEnabled = ProcessInfo.processInfo.environment["CLAUDE_ISLAND_SUPPRESS_CHAT"] != "0"
        if !forceShow, suppressEnabled, isClaudeChatFocused() {
            NSApp.terminate(nil)
            return
        }

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleExternalDismiss),
            name: Notification.Name("com.claudeisland.dismiss"),
            object: nil
        )

        showOverlay()
        startParentWatchIfNeeded()
        startClaudeVisibilityWatchIfNeeded()
    }

    private func startParentWatchIfNeeded() {
        guard let parentPid else { return }
        parentWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            if kill(parentPid, 0) != 0 {
                timer.invalidate()
                self.dismissIslandOnly()
            }
        }
    }

    // Keep the companion synchronized with Claude Code's native UI.
    // If the user switches to the Claude conversation/prompt while an Island is
    // open, the native Claude UI becomes the source of truth and the duplicate
    // Island should disappear immediately instead of waiting for PostToolUse.
    private func startClaudeVisibilityWatchIfNeeded() {
        guard !forceShow else { return }
        claudeVisibilityTimer = Timer.scheduledTimer(withTimeInterval: 0.20, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            if self.isClaudeConversationVisible() {
                timer.invalidate()
                self.dismissIslandOnly()
            }
        }
    }

    private func argument(_ name: String, in args: [String]) -> String? {
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    private func defaultTitle(for state: IslandState) -> String {
        switch state {
        case .permission: return "Permission needed"
        case .question: return "Claude has a question"
        case .working: return "Working on it…"
        case .completed: return "Completed!"
        case .waiting: return "Still cooking…"
        case .error: return "Oops! Something failed"
        case .notification: return "Claude needs you"
        }
    }

    private func defaultMessage(for state: IslandState) -> String {
        switch state {
        case .permission: return "Claude needs your permission to continue"
        case .question: return "Choose an option to continue"
        case .working: return "Claude is working in the background"
        case .completed: return "All tasks finished successfully"
        case .waiting: return "Background work is still running"
        case .error: return "Claude hit an error"
        case .notification: return "Claude is waiting for your attention"
        }
    }

    // MARK: 14-inch MacBook Pro notch geometry

    // Native panel geometry is expressed in logical points. The 14-inch
    // MacBook Pro notch is approximately 650 x 74 physical pixels at 2x Retina,
    // therefore 325 x 37 logical points. Claude Island v0.7.3 treats the hardware
    // notch as the top half of one continuous 325 x 74 point black surface.
    private let macBook14NotchWidth: CGFloat = 325
    private let macBook14NotchHeight: CGFloat = 37
    private let macBook14ExtensionHeight: CGFloat = 37

    private func hasHardwareNotch(_ screen: NSScreen) -> Bool {
        screen.safeAreaInsets.top > 0.5
    }

    private func compactGeometry(for screen: NSScreen) -> (size: NSSize, hardwareHeight: CGFloat) {
        if hasHardwareNotch(screen) {
            // Use the measured 14-inch profile requested for v0.7.1. The physical
            // camera housing occupies the first 37 pt; the lower 37 pt is the
            // visible animated extension.
            return (
                NSSize(width: macBook14NotchWidth, height: macBook14NotchHeight + macBook14ExtensionHeight),
                macBook14NotchHeight
            )
        }

        // Non-notched displays keep a compact fallback rather than pretending a
        // camera housing exists.
        return (NSSize(width: 184, height: 60), 0)
    }

    private var expandedSize: NSSize {
        switch state {
        case .permission: return NSSize(width: 650, height: 206)
        case .question: return NSSize(width: 700, height: questionModel == nil ? 190 : 390)
        case .working, .completed, .waiting, .error, .notification: return NSSize(width: 590, height: 174)
        }
    }

    private func compactFrame(for screen: NSScreen) -> NSRect {
        let screenFrame = screen.frame
        let geometry = compactGeometry(for: screen)

        if hasHardwareNotch(screen) {
            // The panel begins at the physical top edge of the display. The upper
            // 37 pt live behind the real camera housing and the lower 37 pt remain
            // visible, so the result reads as one continuous notch instead of two
            // stacked black cards.
            return NSRect(
                x: screenFrame.midX - geometry.size.width / 2,
                y: screenFrame.maxY - geometry.size.height,
                width: geometry.size.width,
                height: geometry.size.height
            )
        }

        // v0.7.3: on non-notched/external displays the compact black surface
        // is flush with the physical top edge as well. This removes the visible
        // strip/gap above the Island when the same binary is used on a second
        // monitor.
        return NSRect(
            x: screenFrame.midX - geometry.size.width / 2,
            y: screenFrame.maxY - geometry.size.height,
            width: geometry.size.width,
            height: geometry.size.height
        )
    }

    private func expandedFrame(for size: NSSize, screen: NSScreen) -> NSRect {
        let screenFrame = screen.frame

        // v0.7.2: keep the expanded Island glued to the exact same physical
        // top edge as the compact notch surface. Expanding must never move the
        // panel downward; it only grows sideways and toward the bottom. This
        // makes compact -> expanded read as one continuous notch animation.
        let topAnchor = screenFrame.maxY

        return NSRect(
            x: screenFrame.midX - size.width / 2,
            y: topAnchor - size.height,
            width: size.width,
            height: size.height
        )
    }

    private func showOverlay() {
        guard let screen = NSScreen.main else { NSApp.terminate(nil); return }
        let compactGeometry = compactGeometry(for: screen)
        let initialFrame = compactFrame(for: screen)

        let panel = NSPanel(
            // Start slightly collapsed *towards* the safe-area boundary, but never
            // inside the physical notch. The animation then drops into initialFrame.
            contentRect: NSRect(x: initialFrame.origin.x, y: initialFrame.origin.y + 6, width: initialFrame.width, height: initialFrame.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // v0.7.2: no AppKit window shadow in compact mode. Around the hardware
        // notch that shadow can read as two pale horizontal seam lines.
        // Expanded cards re-enable the shadow in expand().
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovableByWindowBackground = false
        panel.becomesKeyOnlyIfNeeded = false

        let view = IslandView(
            presentation: presentation,
            state: state,
            title: title,
            message: message,
            tool: tool,
            project: project,
            session: session,
            fileLabel: fileLabel,
            updateVersion: UpdateChecker.cachedUpdate()?.latestVersion,
            questionModel: questionModel,
            compactSize: compactGeometry.size,
            compactHardwareHeight: compactGeometry.hardwareHeight,
            onExpand: { self.expand() },
            onOpen: { self.focusClaudeCode() },
            onAllow: { self.respondPermission("allow") },
            onDeny: { self.respondPermission("deny") },
            onQuestionSubmit: { self.submitQuestion() },
            onClose: { self.dismissIslandOnly() }
        )

        panel.contentView = NSHostingView(rootView: view)
        self.panel = panel
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(initialFrame, display: true)
        }

        if let name = state.soundName { NSSound(named: name)?.play() }
        if let delay = state.autoDismissDelay {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if ![.permission, .question].contains(self.state) { self.dismissAndTerminate() }
            }
        }
    }

    private func expand() {
        guard !presentation.expanded, let panel, let screen = panel.screen ?? NSScreen.main else { return }
        presentation.expanded = true
        // v0.7.3: keep the expanded panel completely clean. Native window
        // shadow is disabled so no gray/purple-looking halo can appear around
        // the card on different wallpapers/displays.
        panel.hasShadow = false
        let target = expandedFrame(for: expandedSize, screen: screen)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.34
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.88, 0.24, 1.0)
            panel.animator().setFrame(target, display: true)
        }
    }

    private func respondPermission(_ decision: String) {
        guard state == .permission, let decisionFile else { return }
        do { try decision.write(toFile: decisionFile, atomically: true, encoding: .utf8) }
        catch { NSSound.beep(); return }
        dismissAndTerminate()
    }

    private func submitQuestion() {
        guard state == .question, let model = questionModel, let decisionFile else { return }
        if !model.isLast { model.advance(); return }

        guard let data = try? JSONSerialization.data(withJSONObject: model.answers(), options: []),
              let json = String(data: data, encoding: .utf8) else { NSSound.beep(); return }
        do { try json.write(toFile: decisionFile, atomically: true, encoding: .utf8) }
        catch { NSSound.beep(); return }
        dismissAndTerminate()
    }

    @objc private func handleExternalDismiss() {
        dismissIslandOnly()
    }

    // Close only the companion overlay. For interactive Claude hooks this
    // intentionally returns no decision, allowing Claude Code to fall back to
    // its native prompt instead of interpreting the close action as Allow/Deny.
    private func dismissIslandOnly() {
        parentWatchTimer?.invalidate()
        parentWatchTimer = nil
        claudeVisibilityTimer?.invalidate()
        claudeVisibilityTimer = nil
        guard let panel else { NSApp.terminate(nil); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            panel.animator().alphaValue = 0
        } completionHandler: {
            NSApp.terminate(nil)
        }
    }

    private func dismissAndTerminate() {
        parentWatchTimer?.invalidate()
        parentWatchTimer = nil
        claudeVisibilityTimer?.invalidate()
        claudeVisibilityTimer = nil
        guard let panel else { NSApp.terminate(nil); return }
        let size = NSSize(width: 154, height: 46)
        let target = panel.screen.map { screen -> NSRect in
            let compact = compactFrame(for: screen)
            return NSRect(
                x: compact.midX - size.width / 2,
                y: compact.maxY - size.height,
                width: size.width,
                height: size.height
            )
        } ?? panel.frame
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(target, display: true)
        }, completionHandler: {
            panel.orderOut(nil)
            NSApp.terminate(nil)
        })
    }

    private func focusClaudeCode() {
        // Official Claude Code VS Code integration uses Cmd+Esc to toggle focus
        // between the editor and Claude's prompt. If keystroke automation is not
        // permitted, VS Code is still activated as a safe fallback.
        let script = """
        tell application "Visual Studio Code" to activate
        delay 0.18
        tell application "System Events"
            try
                key code 53 using {command down}
            end try
        end tell
        """
        NSAppleScript(source: script)?.executeAndReturnError(nil)
        dismissAndTerminate()
    }

    // MARK: Smart notification suppression

    private func isClaudeChatFocused() -> Bool {
        isClaudeConversationVisible()
    }

    // A short, distinctive slice of this hook's own message. When it's long
    // enough and isn't one of our own generic fallback strings, it's the
    // strongest available signal for "is THIS session's content on screen" -
    // much stronger than "some Claude chat is open somewhere", which is all
    // the old marker-based check could tell you. VS Code may split long text
    // across several accessibility nodes, so we anchor on the first stretch
    // rather than requiring the whole message to appear in one node.
    private var contentFingerprint: String? {
        let generic: Set<String> = [
            "claude needs your permission to continue", "choose an option to continue",
            "choose an answer", "claude is working in the background",
            "all tasks finished successfully", "background work is still running",
            "claude hit an error", "claude is waiting for your attention",
            "claude needs your attention", "claude finished the task",
            "claude needs your input", "claude could not finish this turn",
        ]
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 16, !generic.contains(trimmed.lowercased()) else { return nil }
        return String(trimmed.prefix(64))
    }

    private func isClaudeConversationVisible() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        guard front.bundleIdentifier == "com.microsoft.VSCode" || front.localizedName == "Visual Studio Code" else { return false }

        let appElement = AXUIElementCreateApplication(front.processIdentifier)

        var windowRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &windowRef) == .success,
              let windowRef else { return false }
        let window = unsafeBitCast(windowRef, to: AXUIElement.self)

        // Gate 1 - wrong window entirely. If we know which project/workspace
        // this hook belongs to and the frontmost VS Code window's title
        // doesn't mention it, whatever's on screen can't be this session -
        // a different project is open in front of you, so never suppress.
        // (VS Code puts the open folder name in the title by default; a
        // custom window.title setting can change that format, in which case
        // we just fall through to the checks below instead of guessing.)
        if let project, !project.isEmpty {
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success,
               let windowTitle = titleRef as? String, !windowTitle.isEmpty,
               !windowTitle.lowercased().contains(project.lowercased()) {
                return false
            }
        }

        // Gate 2 - same project, but is it the same *session*? VS Code's
        // Claude Code sidebar can list several concurrent sessions for one
        // workspace in a single window, so matching the window/project alone
        // isn't enough to tell them apart. A content fingerprint - this
        // hook's own message text - actually appearing in the window is
        // decisive: if it's there, this exact session is what you're looking
        // at; if a specific, non-generic fingerprint is nowhere to be found,
        // a sibling session in the same window is almost certainly what's
        // focused instead, so don't suppress.
        if let fingerprint = contentFingerprint {
            return accessibilityContainsText(window, needle: fingerprint, maxDepth: 10, maxNodes: 1400)
        }

        // Gate 3 - no usable fingerprint (short or boilerplate message, e.g.
        // "Claude needs your attention"). Fall back to the old best-effort
        // "some Claude chat is open" heuristic. This can't distinguish
        // sibling sessions in the same window, but it's the same behavior
        // Claude Island shipped with before per-session labeling existed.

        // 3a) Focused element ancestry: cheap and often catches the case where
        // the user's cursor/focus is literally inside the Claude chat input.
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
           let focusedRef {
            var element = unsafeBitCast(focusedRef, to: AXUIElement.self)
            let focusedNeedles = [
                "claude code", "ask claude", "ask claude anything", "claude is thinking",
                "allow this bash command", "permission needed", "new chat", "background agent",
                "send message", "stop response", "tell claude what to do instead",
                "esc to cancel", "allow this"
            ]
            for _ in 0..<18 {
                let text = accessibilityText(element).lowercased()
                if focusedNeedles.contains(where: { text.contains($0) }) { return true }
                var parentRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parentRef) == .success,
                      let parentRef else { break }
                element = unsafeBitCast(parentRef, to: AXUIElement.self)
            }
        }

        // 3b) Inspect the focused window as a whole. VS Code's Claude view is
        // a webview and AX focus sometimes lands on a generic group, so the
        // ancestry above can miss it.
        let windowText = accessibilityText(window).lowercased()
        if windowText.contains("claude code") &&
           (windowText.contains("chat") || windowText.contains("ask claude")) {
            return true
        }

        let markers = accessibilityMarkers(in: window, maxDepth: 8, maxNodes: 900)
        let strongStandalone = [
            "ask claude anything", "allow this bash command", "claude is thinking",
            "stop response", "permission needed", "tell claude what to do instead",
            "esc to cancel", "allow this bash command"
        ]
        if strongStandalone.contains(where: { markers.contains($0) }) { return true }

        // A visible Claude chat usually exposes both its product identity and
        // one of these chat controls. Requiring both avoids suppressing Islands
        // merely because the Claude extension icon/sidebar exists elsewhere.
        let hasClaudeIdentity = markers.contains("claude code") || markers.contains("ask claude")
        let hasChatControl = markers.contains("new chat") || markers.contains("history") ||
            markers.contains("ask claude anything") || markers.contains("send message") ||
            markers.contains("allow this bash command") || markers.contains("permission needed") ||
            markers.contains("tell claude what to do instead") || markers.contains("esc to cancel")
        return hasClaudeIdentity && hasChatControl
    }

    // Breadth-first search for a single substring, stopping as soon as it's
    // found. Separate from accessibilityMarkers below (which collects a whole
    // fixed set of known marker phrases) because a fingerprint is one
    // arbitrary, session-specific string rather than one of a handful of
    // known UI labels - and we want to bail out on the first hit rather than
    // walking the entire node budget every time.
    private func accessibilityContainsText(_ root: AXUIElement, needle: String, maxDepth: Int, maxNodes: Int) -> Bool {
        let target = needle.lowercased()
        guard !target.isEmpty else { return false }
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0

        while !queue.isEmpty && visited < maxNodes {
            let (element, depth) = queue.removeFirst()
            visited += 1
            if accessibilityText(element).lowercased().contains(target) { return true }
            if depth >= maxDepth { continue }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children.prefix(80) { queue.append((child, depth + 1)) }
            }
        }
        return false
    }

    private func accessibilityMarkers(in root: AXUIElement, maxDepth: Int, maxNodes: Int) -> Set<String> {
        let interesting = [
            "claude code", "ask claude", "ask claude anything", "claude is thinking",
            "allow this bash command", "permission needed", "new chat", "history",
            "background agent", "send message", "stop response",
            "tell claude what to do instead", "esc to cancel"
        ]
        var found = Set<String>()
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0

        while !queue.isEmpty && visited < maxNodes {
            let (element, depth) = queue.removeFirst()
            visited += 1
            let text = accessibilityText(element).lowercased()
            for marker in interesting where text.contains(marker) { found.insert(marker) }
            if depth >= maxDepth { continue }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children.prefix(80) { queue.append((child, depth + 1)) }
            }
        }
        return found
    }

    private func accessibilityText(_ element: AXUIElement) -> String {
        let attrs = [kAXTitleAttribute, kAXDescriptionAttribute, kAXRoleDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute, kAXValueAttribute]
        return attrs.compactMap { attr -> String? in
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success, let ref else { return nil }
            if let s = ref as? String { return s }
            if let n = ref as? NSNumber { return n.stringValue }
            return nil
        }.joined(separator: " ")
    }
}

// MARK: - Pixel Claude mascot

struct PixelClaude: View {
    let state: IslandState

    @State private var phase = false
    @State private var entrance = false
    @State private var errorShake: CGFloat = 0

    private let orange = Color(red: 0.90, green: 0.43, blue: 0.28)

    var body: some View {
        ZStack {
            Ellipse()
                .fill(.black.opacity(0.48))
                .frame(width: 62, height: 10)
                .offset(y: 34)
                .scaleEffect(x: shadowScale, y: 1)

            mascot
                .rotationEffect(.degrees(bodyRotation))
                .offset(x: state == .error ? errorShake : horizontalMotion, y: verticalMotion)
                .scaleEffect(entrance ? 1 : 0.72)

            decoration
        }
        .frame(width: 88, height: 82)
        .onAppear { animate() }
    }

    private var mascot: some View {
        ZStack {
            // side arms
            RoundedRectangle(cornerRadius: 2)
                .fill(orange)
                .frame(width: 18, height: 15)
                .offset(x: -32, y: armY)
                .rotationEffect(.degrees(leftArmRotation), anchor: .trailing)

            RoundedRectangle(cornerRadius: 2)
                .fill(orange)
                .frame(width: 18, height: 15)
                .offset(x: 32, y: rightArmY)
                .rotationEffect(.degrees(rightArmRotation), anchor: .leading)

            // main pixel body
            VStack(spacing: 0) {
                Rectangle().fill(orange).frame(width: 48, height: 8)
                Rectangle().fill(orange).frame(width: 62, height: 38)
                Rectangle().fill(orange).frame(width: 48, height: 9)
            }

            eyes
                .offset(y: -7)

            // four little feet
            HStack(spacing: 7) {
                foot(0)
                foot(1)
                foot(2)
                foot(3)
            }
            .offset(y: 31)
        }
        .frame(width: 76, height: 72)
    }

    @ViewBuilder
    private var eyes: some View {
        if state == .error {
            HStack(spacing: 21) {
                xEye
                xEye
            }
        } else if state == .completed {
            HStack(spacing: 21) {
                Capsule().fill(.black.opacity(0.88)).frame(width: 8, height: 3).rotationEffect(.degrees(18))
                Capsule().fill(.black.opacity(0.88)).frame(width: 8, height: 3).rotationEffect(.degrees(-18))
            }
        } else if state == .working {
            HStack(spacing: 21) {
                Rectangle().fill(.black.opacity(0.9)).frame(width: 5, height: phase ? 8 : 3)
                Rectangle().fill(.black.opacity(0.9)).frame(width: 5, height: phase ? 3 : 8)
            }
        } else {
            HStack(spacing: 22) {
                Rectangle().fill(.black.opacity(0.9)).frame(width: 5, height: 10)
                Rectangle().fill(.black.opacity(0.9)).frame(width: 5, height: 10)
            }
        }
    }

    private var xEye: some View {
        ZStack {
            Capsule().fill(.black.opacity(0.9)).frame(width: 10, height: 3).rotationEffect(.degrees(45))
            Capsule().fill(.black.opacity(0.9)).frame(width: 10, height: 3).rotationEffect(.degrees(-45))
        }
        .frame(width: 10, height: 10)
    }

    private func foot(_ index: Int) -> some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(orange)
            .frame(width: 7, height: 13)
            .offset(y: footOffset(index))
            .rotationEffect(.degrees(footRotation(index)), anchor: .top)
    }

    private func footOffset(_ index: Int) -> CGFloat {
        switch state {
        case .permission:
            return phase == index.isMultiple(of: 2) ? -2 : 2
        case .working:
            return phase == index.isMultiple(of: 2) ? -5 : 3
        case .waiting:
            return phase == index.isMultiple(of: 2) ? -3 : 1
        case .completed:
            return phase ? -2 : 0
        default:
            return 0
        }
    }

    private func footRotation(_ index: Int) -> Double {
        guard [.permission, .working, .waiting].contains(state) else { return 0 }
        let forward = index.isMultiple(of: 2) ? 13.0 : -13.0
        return phase ? forward : -forward
    }

    private var armY: CGFloat { state == .question ? (phase ? -13 : 2) : 0 }
    private var rightArmY: CGFloat { state == .question ? (phase ? -17 : -3) : 0 }
    private var leftArmRotation: Double { state == .question ? (phase ? -28 : 6) : 0 }
    private var rightArmRotation: Double { state == .question ? (phase ? 42 : -8) : 0 }

    private var bodyRotation: Double {
        switch state {
        case .permission: return phase ? 2.5 : -2.5
        case .question: return phase ? 5 : -4
        case .working: return phase ? 3 : -3
        case .waiting: return phase ? 2 : -2
        case .completed: return phase ? 1.5 : -1.5
        default: return 0
        }
    }

    private var horizontalMotion: CGFloat {
        switch state {
        case .working: return phase ? 4 : -4
        case .waiting: return phase ? 2 : -2
        default: return 0
        }
    }

    private var verticalMotion: CGFloat {
        switch state {
        case .completed: return phase ? -9 : 2
        case .question: return phase ? -2 : 2
        case .permission: return phase ? -1 : 1
        case .working: return phase ? -2 : 1
        default: return 0
        }
    }

    private var shadowScale: CGFloat {
        state == .completed && phase ? 0.72 : 1.0
    }

    @ViewBuilder
    private var decoration: some View {
        switch state {
        case .permission:
            Image(systemName: "lock.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .padding(7)
                .background(Circle().fill(.black.opacity(0.92)))
                .overlay(Circle().stroke(.white.opacity(0.10), lineWidth: 1))
                .offset(x: 29, y: -27)
                .scaleEffect(phase ? 1.08 : 0.92)

        case .question:
            Text("?")
                .font(.system(size: 20, weight: .black, design: .rounded))
                .foregroundStyle(orange)
                .offset(x: 28, y: phase ? -35 : -29)
                .rotationEffect(.degrees(phase ? 8 : -8))

        case .working:
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(orange).frame(width: 5, height: 5)
                        .opacity(phase == (i == 1) ? 1 : 0.38)
                }
            }
            .offset(x: 33, y: 20)

        case .completed:
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .black))
                .foregroundStyle(.white)
                .padding(7)
                .background(Circle().fill(Color.green.opacity(0.88)))
                .offset(x: 29, y: -27)
                .scaleEffect(phase ? 1.18 : 0.72)

            sparkle(x: -34, y: -25, delay: false)
            sparkle(x: 34, y: -15, delay: true)

        case .waiting:
            Image(systemName: "clock.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(orange)
                .padding(6)
                .background(Circle().fill(.black.opacity(0.90)))
                .offset(x: 30, y: -26)
                .rotationEffect(.degrees(phase ? 8 : -8))

        case .error:
            Image(systemName: "exclamationmark")
                .font(.system(size: 12, weight: .black))
                .foregroundStyle(.white)
                .padding(7)
                .background(Circle().fill(Color.red.opacity(0.9)))
                .offset(x: 29, y: -27)

        case .notification:
            sparkle(x: 32, y: -23, delay: false)
        }
    }

    private func sparkle(x: CGFloat, y: CGFloat, delay: Bool) -> some View {
        Image(systemName: "sparkle")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(orange)
            .offset(x: x, y: y)
            .scaleEffect(phase == delay ? 0.65 : 1.2)
            .opacity(phase == delay ? 0.35 : 1)
    }

    private func animate() {
        withAnimation(.spring(response: 0.36, dampingFraction: 0.62)) { entrance = true }

        if state == .error {
            withAnimation(.linear(duration: 0.075).repeatCount(8, autoreverses: true)) { errorShake = 5 }
            return
        }

        let duration: Double
        switch state {
        case .permission: duration = 0.46
        case .question: duration = 0.66
        case .working: duration = 0.34
        case .completed: duration = 0.48
        case .waiting: duration = 0.65
        case .notification: duration = 0.95
        case .error: duration = 0.1
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            withAnimation(.easeInOut(duration: duration).repeatForever(autoreverses: true)) { phase = true }
        }
    }
}

// MARK: - Views

struct NotchShape: Shape {
    var radius: CGFloat = 28
    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.width / 2, rect.height / 2)
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addLine(to: CGPoint(x: rect.maxX, y: 0))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: 0, y: rect.maxY - r), control: CGPoint(x: 0, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

struct IslandView: View {
    @ObservedObject var presentation: IslandPresentationModel
    let state: IslandState
    let title: String
    let message: String
    let tool: String?
    let project: String?
    let session: String?
    let fileLabel: String?
    let updateVersion: String?
    let questionModel: QuestionModel?
    let compactSize: NSSize
    let compactHardwareHeight: CGFloat
    let onExpand: () -> Void
    let onOpen: () -> Void
    let onAllow: () -> Void
    let onDeny: () -> Void
    let onQuestionSubmit: () -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack {
            if presentation.expanded { expandedView.transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top))) }
            else { collapsedView.transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top))) }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: presentation.expanded)
    }

    private var notchBackground: some View {
        // v0.7.3: intentionally no outer stroke. The expanded Island should be
        // one uninterrupted black surface without an accent-colored frame.
        NotchShape(radius: presentation.expanded ? 30 : 24)
            .fill(Color.black)
    }

    private var collapsedView: some View {
        Button(action: onExpand) {
            ZStack(alignment: .top) {
                // One black surface spans both the physical camera housing and
                // Claude Island's visible extension. On a 14-inch MacBook Pro the
                // upper 37 pt are hidden by hardware; no border is drawn there, so
                // the software extension visually fuses with the real notch.
                NotchShape(radius: 24)
                    .fill(Color.black)

                // v0.7.2 seam mask: keep the entire hardware-notch band and a
                // few points below it absolute black. This hides menu-bar /
                // anti-aliasing seams at the two upper shoulders and makes the
                // physical notch + software extension read as one surface.
                if compactHardwareHeight > 0 {
                    Rectangle()
                        .fill(Color.black)
                        .frame(height: compactHardwareHeight + 4)
                        .frame(maxWidth: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                }

                VStack(spacing: 0) {
                    if compactHardwareHeight > 0 {
                        Color.clear
                            .frame(height: compactHardwareHeight)
                            .allowsHitTesting(false)
                    }

                    ZStack {
                        PixelClaude(state: state)
                            .scaleEffect(compactHardwareHeight > 0 ? 0.36 : 0.47)
                            .frame(width: compactHardwareHeight > 0 ? 42 : 48, height: compactHardwareHeight > 0 ? 34 : 48)
                            .clipped()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .padding(.horizontal, 10)
                    .padding(.bottom, compactHardwareHeight > 0 ? 2 : 6)
                }
            }
            .frame(width: compactSize.width, height: compactSize.height)
            .contentShape(Rectangle())
            .clipped()
        }
        .buttonStyle(.plain)
        .help("Open Claude Island")
    }

    @ViewBuilder
    private var expandedView: some View {
        if state == .question, let questionModel {
            QuestionIslandView(model: questionModel, message: message, project: project, session: session, onOpen: onOpen, onSubmit: onQuestionSubmit, onClose: onClose)
        } else if state == .permission {
            permissionView
        } else {
            statusView
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            PixelClaude(state: state)
                .frame(width: 96, height: 86)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    if let tool, !tool.isEmpty {
                        Text(tool)
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(state.accent)
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(state.accent.opacity(0.14)).clipShape(Capsule())
                    }
                    if state != .permission, let updateVersion, !updateVersion.isEmpty {
                        Text("v\(updateVersion) mevcut")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.white.opacity(0.08)).clipShape(Capsule())
                    }
                }
                Text(message)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(3)
                    .truncationMode(.tail)

                sessionSubtitle
            }
            Spacer(minLength: 10)
        }
    }

    // Which session/project (and file, when known) this card belongs to.
    // Only shown when the hook actually told us - older hook scripts that
    // haven't been updated simply omit it, so this stays invisible for them.
    @ViewBuilder
    private var sessionSubtitle: some View {
        if (project?.isEmpty == false) || (session?.isEmpty == false) || (fileLabel?.isEmpty == false) {
            HStack(spacing: 5) {
                if let project, !project.isEmpty {
                    Image(systemName: "folder.fill").font(.system(size: 9))
                    Text(project)
                }
                if let fileLabel, !fileLabel.isEmpty {
                    Text("·")
                    Image(systemName: "doc.fill").font(.system(size: 9))
                    Text(fileLabel)
                }
                if let session, !session.isEmpty {
                    Text("·")
                    Text("#\(session)")
                }
            }
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(0.40))
            .lineLimit(1)
            .padding(.top, 1)
        }
    }

    private var goToClaudeButton: some View {
        Button(action: onOpen) {
            HStack(spacing: 9) {
                Image(systemName: "arrow.right.to.line.compact")
                    .font(.system(size: 15, weight: .semibold))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Go to Claude Code").font(.system(size: 12, weight: .bold, design: .rounded))
                    Text("Open conversation").font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.42))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 13)
            .frame(height: 48)
            .background(.white.opacity(0.065))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.09), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.52))
                .frame(width: 20, height: 20)
                .background(.white.opacity(0.045))
                .overlay(Circle().stroke(.white.opacity(0.08), lineWidth: 0.7))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Close Claude Island")
    }

    private var statusView: some View {
        HStack(spacing: 18) {
            header
            goToClaudeButton
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 18)
        .frame(width: 590, height: 174)
        .background(notchBackground)
        .overlay(alignment: .topTrailing) { closeButton.padding(.top, 12).padding(.trailing, 14) }
    }

    private var permissionView: some View {
        VStack(spacing: 13) {
            header
            HStack(spacing: 10) {
                Spacer(minLength: 96)
                Button(action: onDeny) {
                    Label("Deny", systemImage: "xmark")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .frame(width: 112, height: 38)
                        .background(.white.opacity(0.075))
                        .overlay(RoundedRectangle(cornerRadius: 11).stroke(.white.opacity(0.06)))
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.80))

                Button(action: onAllow) {
                    Label("Allow once", systemImage: "checkmark")
                        .font(.system(size: 12, weight: .black, design: .rounded))
                        .frame(width: 150, height: 38)
                        .background(.white).foregroundStyle(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)

                goToClaudeButton
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 22)
        .padding(.bottom, 16)
        .frame(width: 650, height: 206)
        .background(notchBackground)
        .overlay(alignment: .topTrailing) { closeButton.padding(.top, 12).padding(.trailing, 14) }
    }
}

struct QuestionIslandView: View {
    @ObservedObject var model: QuestionModel
    let message: String
    let project: String?
    let session: String?
    let onOpen: () -> Void
    let onSubmit: () -> Void
    let onClose: () -> Void
    private let accent = Color(red: 0.90, green: 0.43, blue: 0.28)

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 14) {
                PixelClaude(state: .question).frame(width: 96, height: 86)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(model.current?.header ?? "Claude has a question")
                            .font(.system(size: 18, weight: .bold, design: .rounded)).foregroundStyle(.white)
                        Spacer()
                        if model.payload.questions.count > 1 {
                            Text("\(model.index + 1)/\(model.payload.questions.count)")
                                .font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.38))
                        }
                    }
                    Text(model.current?.question ?? message)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.76)).lineLimit(3)
                    if (project?.isEmpty == false) || (session?.isEmpty == false) {
                        HStack(spacing: 5) {
                            if let project, !project.isEmpty {
                                Image(systemName: "folder.fill").font(.system(size: 9))
                                Text(project)
                            }
                            if let session, !session.isEmpty {
                                Text("·")
                                Text("#\(session)")
                            }
                        }
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.38))
                    }
                }
                Button(action: onOpen) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Go to Claude Code", systemImage: "arrow.right.to.line.compact")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                        Text("Open conversation").font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.4))
                    }
                    .padding(.horizontal, 12).frame(height: 46)
                    .background(.white.opacity(0.065)).clipShape(RoundedRectangle(cornerRadius: 11))
                }
                .buttonStyle(.plain).foregroundStyle(.white)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.52))
                        .frame(width: 20, height: 20)
                        .background(.white.opacity(0.045))
                        .overlay(Circle().stroke(.white.opacity(0.08), lineWidth: 0.7))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Close Claude Island")
            }

            if let question = model.current {
                VStack(spacing: 7) {
                    ForEach(question.options, id: \.label) { option in
                        Button {
                            model.toggle(option.label)
                            if question.multiSelect != true {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { onSubmit() }
                            }
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: model.isSelected(option.label) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(model.isSelected(option.label) ? accent : Color.white.opacity(0.30))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(option.label).font(.system(size: 12, weight: .bold, design: .rounded))
                                    if let description = option.description, !description.isEmpty {
                                        Text(description).font(.system(size: 10, weight: .medium, design: .rounded))
                                            .foregroundStyle(.white.opacity(0.44)).lineLimit(1)
                                    }
                                }
                                Spacer()
                            }
                            .foregroundStyle(.white).padding(.horizontal, 11)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(model.isSelected(option.label) ? accent.opacity(0.14) : Color.white.opacity(0.055))
                            .overlay(RoundedRectangle(cornerRadius: 11).stroke(model.isSelected(option.label) ? accent.opacity(0.52) : Color.white.opacity(0.055), lineWidth: 1))
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                if question.multiSelect == true {
                    HStack {
                        Text("Choose one or more").font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.35))
                        Spacer()
                        Button(model.isLast ? "Send" : "Next") { onSubmit() }
                            .buttonStyle(.borderedProminent).tint(accent).disabled(!model.hasSelection)
                    }
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 18)
        .frame(width: 700)
        .frame(minHeight: 260, maxHeight: 390)
        .background(
            // v0.7.3: no outer accent frame around expanded question cards.
            NotchShape(radius: 30).fill(Color.black)
        )
    }
}

let app = NSApplication.shared
let delegate = OverlayController()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
