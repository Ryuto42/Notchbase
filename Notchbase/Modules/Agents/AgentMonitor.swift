import AppKit
import Observation

@Observable
final class AgentMonitor {
    struct Completion: Equatable {
        var title: String
        var tool: AgentSession.Tool
        var at: Date
    }

    struct Attention: Identifiable, Equatable {
        enum Kind { case permission, question }
        let id: String
        var kind: Kind
        var tool: AgentSession.Tool
        var title: String
        var host: String?
        var toolUses: Set<String>
        var at: Date
    }

    private(set) var sessions: [AgentSession] = []
    private(set) var attention: [Attention] = []

    var currentAttention: Attention? { attention.last }

    func attention(for id: String) -> Attention? { attention.first { $0.id == id } }

    func applyDemo(_ demo: [AgentSession]) { sessions = demo }
    private(set) var announcement: Completion?
    @ObservationIgnored private var announcementTask: Task<Void, Never>?

    @ObservationIgnored private var wasWorking: Set<String> = []

    @ObservationIgnored private var readers: [URL: TranscriptReader] = [:]
    @ObservationIgnored private var codexTitles: [String: String] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var stream: FSEventStreamRef?
    @ObservationIgnored private var acknowledged: Set<String> = []
    @ObservationIgnored private var activationObserver: NSObjectProtocol?

    private let claudeRoot = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".claude/projects")
    private let codexRoot = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".codex/sessions")
    private let codexIndex = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".codex/session_index.jsonl")

    var workingSessions: [AgentSession] { sessions.filter { $0.status == .working } }

    func start() {
        loadCodexTitles()
        scan()
        watch()
        let timer = Timer(timeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { self.scan() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let bundleID = app?.bundleIdentifier else { return }
            MainActor.assumeIsolated { self.acknowledge(host: bundleID) }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func watch() {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let paths = [claudeRoot.path, codexRoot.path, AttentionHook.inbox.path] as CFArray
        guard let stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            MainActor.assumeIsolated {
                Unmanaged<AgentMonitor>.fromOpaque(info).takeUnretainedValue().scan()
            }
        }, &context, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1,
           FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    // MARK: - Scanning

    private func scan() {
        guard !Debug.isDemo else { return }
        let days = Double(max(1, Preferences.shared.agentHistoryDays))
        let cutoff = Date().addingTimeInterval(-60 * 60 * 24 * days)
        var found: [AgentSession] = []
        var live: Set<String> = []
        var subagents: [String: (modified: Date, working: Bool)] = [:]

        for url in transcripts(in: claudeRoot, modifiedAfter: cutoff) where Self.isSubagent(url) {
            guard let modified = modificationDate(of: url) else { continue }
            let reader = readers[url] ?? TranscriptReader(url: url, tool: .claude)
            readers[url] = reader
            reader.refresh()
            live.insert(url.path)
            let parent = url.deletingLastPathComponent().deletingLastPathComponent().path + ".jsonl"
            let working = (reader.turnOpen || reader.hasBackgroundTasks)
                && Date().timeIntervalSince(modified) < AgentSession.workingWindow
            let previous = subagents[parent]
            subagents[parent] = (max(previous?.modified ?? modified, modified), (previous?.working ?? false) || working)
        }

        for (root, tool) in [(claudeRoot, AgentSession.Tool.claude), (codexRoot, .codex)] {
            for url in transcripts(in: root, modifiedAfter: cutoff) where !Self.isSubagent(url) {
                guard let modified = modificationDate(of: url) else { continue }

                let reader = readers[url] ?? TranscriptReader(url: url, tool: tool)
                readers[url] = reader
                reader.refresh()
                live.insert(url.path)

                let children = subagents[url.path]
                var session = AgentSession(id: url.path,
                                           tool: tool,
                                           title: title(for: url, tool: tool, reader: reader),
                                           lastActivity: max(modified, children?.modified ?? modified),
                                           tokens: reader.tokens,
                                           directory: reader.directory)
                session.turnOpen = reader.turnOpen
                session.subagentsWorking = children?.working ?? false
                session.backgroundPending = reader.hasBackgroundTasks
                session.interrupted = reader.interrupted
                found.append(session)
            }
        }

        let sorted = found.sorted { $0.lastActivity > $1.lastActivity }
        if sorted != sessions { sessions = sorted }
        noteCompletions(in: sessions)
        readers = readers.filter { live.contains($0.key.path) }
        updateAttention()
    }

    // MARK: - Attention

    func acknowledge(host bundleID: String) {
        acknowledge { $0.host == bundleID }
    }

    func acknowledge(id: String) {
        acknowledge { $0.id == id }
    }

    private func acknowledge(where match: (Attention) -> Bool) {
        let matched = attention.filter(match)
        guard !matched.isEmpty else { return }
        for alert in matched { acknowledged.formUnion(alert.toolUses) }
        attention.removeAll(where: match)
    }

    private struct HookEvent {
        var path: String
        var kind: Attention.Kind
        var host: String?
    }

    private func updateAttention() {
        let events = drainInbox()
        guard Preferences.shared.attentionAlerts else {
            if !attention.isEmpty { attention = [] }
            return
        }
        var list = attention
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        for event in events {
            let reader = reader(for: event.path)
            let host = event.host ?? (reader?.entrypoint == "claude-desktop" ? AgentSession.Tool.claude.appBundleID : nil)
            let toolUses = Set(reader.map { Array($0.pendingTools.keys) } ?? [])
            if host != nil, host == frontmost {
                acknowledged.formUnion(toolUses)
                continue
            }
            add(Attention(id: event.path, kind: event.kind, tool: .claude,
                          title: sessions.first { $0.id == event.path }?.title ?? "Claude",
                          host: host, toolUses: toolUses, at: Date()), into: &list)
        }

        for (url, reader) in readers where reader.tool == .claude && !Self.isSubagent(url) {
            let questions = reader.pendingQuestions.subtracting(acknowledged)
            guard !questions.isEmpty,
                  let session = sessions.first(where: { $0.id == url.path }), session.status != .finished
            else { continue }
            let host = reader.entrypoint == "claude-desktop" ? AgentSession.Tool.claude.appBundleID : nil
            if host != nil, host == frontmost {
                acknowledged.formUnion(questions)
                continue
            }
            add(Attention(id: url.path, kind: .question, tool: .claude, title: session.title,
                          host: host, toolUses: questions, at: Date()), into: &list)
        }

        list = list.compactMap { alert in
            guard let reader = reader(for: alert.id) else { return nil }
            var alert = alert
            let pending = Set(reader.pendingTools.keys)
            if alert.toolUses.isEmpty {
                alert.toolUses = pending
                return alert
            }
            return alert.toolUses.isDisjoint(with: pending) ? nil : alert
        }
        if list != attention { attention = list }
    }

    private func add(_ alert: Attention, into list: inout [Attention]) {
        if let index = list.firstIndex(where: { $0.id == alert.id }) {
            list[index].toolUses.formUnion(alert.toolUses)
            if alert.kind == .permission { list[index].kind = .permission }
            list[index].host = list[index].host ?? alert.host
        } else {
            list.append(alert)
            Debug.log("attention: \(alert.kind) \(alert.title)")
        }
    }

    private func reader(for path: String) -> TranscriptReader? {
        readers.first { $0.key.path == path }?.value
    }

    private func drainInbox() -> [HookEvent] {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(
            at: AttentionHook.inbox, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return [] }
        var events: [HookEvent] = []
        for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where url.pathExtension == "json" {
            defer { try? manager.removeItem(at: url) }
            guard let modified = modificationDate(of: url), Date().timeIntervalSince(modified) < 900,
                  let text = try? String(contentsOf: url, encoding: .utf8),
                  let newline = text.firstIndex(of: "\n") else { continue }
            let host = text[..<newline].trimmingCharacters(in: .whitespaces)
            guard let object = try? JSONSerialization.jsonObject(with: Data(text[text.index(after: newline)...].utf8))
                    as? [String: Any],
                  let path = object["transcript_path"] as? String else { continue }
            let kind: Attention.Kind
            switch (object["hook_event_name"] as? String, object["notification_type"] as? String) {
            case ("PermissionRequest", _):
                kind = (object["tool_name"] as? String) == "AskUserQuestion" ? .question : .permission
            case ("Notification", "permission_prompt"): kind = .permission
            case ("Notification", "elicitation_dialog"): kind = .question
            default: continue
            }
            events.append(HookEvent(path: path, kind: kind, host: host.isEmpty ? nil : host))
        }
        return events
    }

    private static func isSubagent(_ url: URL) -> Bool {
        url.deletingLastPathComponent().lastPathComponent == "subagents"
    }

    private func noteCompletions(in sessions: [AgentSession]) {
        let working = Set(sessions.filter { $0.status == .working }.map(\.id))
        let finished = wasWorking.subtracting(working)
        if let id = finished.first, let session = sessions.first(where: { $0.id == id }),
           !session.interrupted, !session.turnOpen, !session.subagentsWorking, !session.backgroundPending {
            announce(Completion(title: session.title, tool: session.tool, at: Date()))
            Debug.log("completion: \(session.title)")
        }
        if !working.isEmpty || !wasWorking.isEmpty {
            Debug.log("working=\(working.count) was=\(wasWorking.count)")
        }
        wasWorking = working
    }

    private func announce(_ completion: Completion) {
        announcement = completion
        announcementTask?.cancel()
        announcementTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, Preferences.shared.announceSeconds)))
            guard !Task.isCancelled else { return }
            self?.announcement = nil
        }
    }

    private func transcripts(in root: URL, modifiedAfter cutoff: Date) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var results: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                  let modified = values.contentModificationDate, modified >= cutoff else { continue }
            results.append(url)
        }
        return results
    }

    private func modificationDate(of url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    // MARK: - Titles

    private func title(for url: URL, tool: AgentSession.Tool, reader: TranscriptReader) -> String {
        if let title = reader.title, !title.isEmpty { return title }
        switch tool {
        case .claude:
            let folder = url.deletingLastPathComponent().lastPathComponent
            return folder.split(separator: "-").last.map(String.init) ?? "Claude session"
        case .codex:
            let name = url.deletingPathExtension().lastPathComponent
            let id = name.split(separator: "-").suffix(5).joined(separator: "-")
            return codexTitles[id] ?? "Codex session"
        }
    }

    private func loadCodexTitles() {
        guard let data = try? Data(contentsOf: codexIndex),
              let text = String(data: data, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = object["id"] as? String,
                  let name = object["thread_name"] as? String else { continue }
            codexTitles[id] = name
        }
    }
}
