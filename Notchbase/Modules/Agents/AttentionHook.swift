import Foundation
import Observation

@Observable
final class AttentionHook {
    static let shared = AttentionHook()

    private(set) var isInstalled = false
    private(set) var lastError: String?

    static let inbox = Paths.directory("Attention")
    private static let script = Paths.file("notchbase-attention.sh")
    private static let marker = "notchbase-attention"
    private static let settings = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/settings.json")

    private static let events: [(event: String, matcher: String)] = [
        ("PermissionRequest", "*"),
        ("Notification", "permission_prompt|elicitation_dialog"),
    ]

    private static let scriptBody = """
    #!/bin/sh
    dir="$HOME/Library/Application Support/Notchbase/Attention"
    mkdir -p "$dir" 2>/dev/null || exit 0
    tmp="$dir/.$$.tmp"
    { printf '%s\\n' "${__CFBundleIdentifier:-}"; cat; } > "$tmp" 2>/dev/null && mv "$tmp" "$dir/$(date +%s)-$$.json"
    exit 0

    """

    private init() {
        isInstalled = Self.readHooks().map(Self.containsMarker) ?? false
        if isInstalled { writeScript() }
    }

    func install() {
        lastError = nil
        guard writeScript() else { return }
        var root = Self.readSettings() ?? [:]
        var hooks = Self.stripped(root["hooks"] as? [String: Any] ?? [:])
        let command = "'" + Self.script.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        for (event, matcher) in Self.events {
            var groups = hooks[event] as? [[String: Any]] ?? []
            groups.append(["matcher": matcher,
                           "hooks": [["type": "command", "command": command, "timeout": 5]]])
            hooks[event] = groups
        }
        root["hooks"] = hooks
        if save(root) { isInstalled = true }
    }

    func uninstall() {
        lastError = nil
        guard var root = Self.readSettings(), let hooks = root["hooks"] as? [String: Any] else {
            isInstalled = false
            return
        }
        root["hooks"] = Self.stripped(hooks)
        if save(root) { isInstalled = false }
    }

    @discardableResult
    private func writeScript() -> Bool {
        do {
            try Self.scriptBody.write(to: Self.script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Self.script.path)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    private func save(_ root: [String: Any]) -> Bool {
        do {
            let manager = FileManager.default
            try manager.createDirectory(at: Self.settings.deletingLastPathComponent(), withIntermediateDirectories: true)
            if manager.fileExists(atPath: Self.settings.path) {
                let backup = Self.settings.appendingPathExtension("notchbase-backup")
                try? manager.removeItem(at: backup)
                try manager.copyItem(at: Self.settings, to: backup)
            }
            let data = try JSONSerialization.data(withJSONObject: root,
                                                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: Self.settings, options: .atomic)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    private static func readSettings() -> [String: Any]? {
        guard let data = try? Data(contentsOf: settings) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func readHooks() -> [String: Any]? {
        readSettings()?["hooks"] as? [String: Any]
    }

    private static func isOurs(_ group: [String: Any]) -> Bool {
        (group["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String)?.contains(marker) == true }
    }

    private static func containsMarker(_ hooks: [String: Any]) -> Bool {
        hooks.values.contains { ($0 as? [[String: Any]] ?? []).contains(where: isOurs) }
    }

    private static func stripped(_ hooks: [String: Any]) -> [String: Any] {
        var result = hooks
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else { continue }
            let kept = groups.filter { !isOurs($0) }
            result[event] = kept.isEmpty ? nil : kept
        }
        return result
    }
}
