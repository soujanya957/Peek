import AppKit

/// Actions the app runs itself when a key is pressed on a layer.
/// The keyboard sends nothing for those keys; the app sees the physical press.
/// Config: ~/.config/peek/launcher.json
///   { "layer": 5, "keys": [
///       { "key": "g", "label": "Ghostty", "app": "Ghostty" },                 open an app
///       { "key": "h", "label": "GitHub", "url": "https://github.com" },        open a link
///       { "key": "x", "label": "Snip", "shell": "screencapture -ic" },         run a shell command
///       { "key": "d", "layer": 7, "label": "D", "workspace": "D", "hint": "Dia",
///         "aerospace": ["workspace D"] },                                      AeroSpace commands, in order
///       { "key": "d", "layer": 7, "shift": true, "label": "→ D",
///         "aerospace": ["move-node-to-workspace D", "workspace D"] },          same key with Shift held
///       { "key": ",", "when": "Ghostty", "label": "Split", "shell": "tmux split-window -h" } ] }
/// "key" is the letter or symbol that position types on the base layer; "pos": [row, col] names a
/// position directly instead. "layer" puts an entry on a layer other than the launcher layer.
/// "when" limits an entry to when that app is frontmost. "shift" makes it the Shift-held variant.
/// "workspace" shows what is open on that AeroSpace workspace under the label ("hint" if it is empty).
struct Launcher {
    struct Action {
        let label: String
        let commands: [[String]]
        var whenApp: String? = nil
        var shift = false
        var workspace: String? = nil
        var hint: String? = nil

        /// Small second line: the app currently on this action's workspace, else its usual one.
        var sub: String? {
            guard let workspace else { return nil }
            return Launcher.workspaceApps[workspace] ?? hint
        }
    }

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/peek/launcher.json")
    private static let aerospace = ["/opt/homebrew/bin/aerospace", "/usr/local/bin/aerospace"]
        .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "aerospace"

    /// Workspace name -> what is open there, refreshed whenever a workspace layer is held.
    nonisolated(unsafe) static var workspaceApps: [String: String] = [:]

    var layer = -1
    /// Layers whose keys are app actions, so the overlay shows while they are held.
    var showLayers = Set<Int>()
    /// Layers that show the overlay only after being held this long without a decision.
    var showAfter: [Int: TimeInterval] = [:]
    /// Extra keys that select the "shift" variant of an action while held, like Shift does:
    /// "variantKeys": [[row, col], ...]
    var variantKeys = Set<Int>()
    /// Layers with workspace keys, whose labels need the live window list.
    var workspaceLayers = Set<Int>()
    /// Friendly layer names for the overlay: "names": { "1": "Symbols", ... }
    var names: [Int: String] = [:]
    private var actions: [Int: [Int: [Action]]] = [:]  // layer -> matrix index -> candidates

    /// The action for a key right now: the Shift variant if Shift is held and one exists,
    /// and within that the one written for the frontmost app if any.
    func action(layer: Int, key: Int, shift: Bool) -> Action? {
        guard var list = actions[layer]?[key] else { return nil }
        let shifted = list.filter { $0.shift }
        list = shift && !shifted.isEmpty ? shifted : list.filter { !$0.shift }
        let front = NSWorkspace.shared.frontmostApplication?.localizedName
        return list.first { $0.whenApp != nil && $0.whenApp == front } ?? list.first { $0.whenApp == nil }
    }

    static func load(for board: Board) -> Launcher {
        var out = Launcher()
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let layer = obj["layer"] as? Int, let keys = obj["keys"] as? [[String: Any]]
        else { return out }
        out.layer = layer
        out.showLayers = Set((obj["showLayers"] as? [Int]) ?? [layer])
        for pos in (obj["variantKeys"] as? [[Int]]) ?? [] where pos.count == 2 {
            out.variantKeys.insert(pos[0] * board.cols + pos[1])
        }
        for (k, v) in (obj["showAfter"] as? [String: Double]) ?? [:] { if let n = Int(k) { out.showAfter[n] = v } }
        for (k, v) in (obj["names"] as? [String: String]) ?? [:] { if let n = Int(k) { out.names[n] = v } }

        // Base-layer legend -> matrix index, so the config can say "g" instead of row/col.
        var position: [String: Int] = [:]
        for key in board.keys {
            let i = board.index(key)
            let name = Keycode.legend(board.layers[0][i]).main.lowercased()
            if !name.isEmpty, position[name] == nil { position[name] = i }
        }

        for entry in keys {
            let idx: Int
            if let pos = entry["pos"] as? [Int], pos.count == 2 { idx = pos[0] * board.cols + pos[1] }
            else if let name = (entry["key"] as? String)?.lowercased(), let i = position[name] { idx = i }
            else { continue }
            let commands: [[String]]
            if let app = entry["app"] as? String { commands = [["/usr/bin/open", "-a", app]] }
            else if let link = entry["url"] as? String { commands = [["/usr/bin/open", link]] }
            else if let shell = entry["shell"] as? String { commands = [["/bin/zsh", "-lc", shell]] }
            else if let list = entry["aerospace"] as? [String] {
                commands = list.map { [aerospace] + $0.split(separator: " ").map(String.init) }
            } else { continue }
            let onLayer = entry["layer"] as? Int ?? layer
            let action = Action(label: entry["label"] as? String ?? "", commands: commands,
                                whenApp: entry["when"] as? String, shift: entry["shift"] as? Bool ?? false,
                                workspace: entry["workspace"] as? String, hint: entry["hint"] as? String)
            if action.workspace != nil { out.workspaceLayers.insert(onLayer) }
            out.actions[onLayer, default: [:]][idx, default: []].append(action)
        }
        return out
    }

    /// Asks AeroSpace which apps are on which workspace, off the main thread.
    static func refreshWorkspaces() {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: aerospace)
            p.arguments = ["list-windows", "--all", "--format", "%{workspace}|%{app-name}"]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            p.waitUntilExit()
            var apps: [String: [String]] = [:]
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2, !apps[parts[0], default: []].contains(parts[1]) else { continue }
                apps[parts[0], default: []].append(parts[1])
            }
            // "Ghostty", or "Dia +2" when several apps share the workspace.
            let summary = apps.mapValues { list -> String in
                let first = list[0].split(separator: " ").first.map(String.init) ?? list[0]
                return list.count > 1 ? "\(first) +\(list.count - 1)" : first
            }
            DispatchQueue.main.async { workspaceApps = summary }
        }
    }

    /// Runs the action's commands one after another, off the main thread.
    static func run(_ action: Action) {
        DispatchQueue.global(qos: .userInitiated).async {
            for command in action.commands {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: command[0])
                p.arguments = Array(command.dropFirst())
                p.standardInput = FileHandle.nullDevice
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { return }
                p.waitUntilExit()
            }
        }
    }
}
