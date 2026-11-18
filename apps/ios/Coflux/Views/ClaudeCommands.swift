import CofluxClientCore
import Foundation
import Observation
import SwiftUI
import UIKit

// MARK: - Reading Claude's commands (plan 20261118-ios-claude-command-panel)

/// One slash command Claude offers: a built-in, a skill or a plugin command (`plugin:name`).
struct ClaudeCommand: Identifiable, Equatable, Sendable {
    let name: String
    let description: String
    let argumentHint: String
    /// One of Claude's own commands (`/clear`, `/compact`…), which Claude keeps no usage of.
    var builtin = false

    var id: String { name }

    /// The index letter it files under: its first letter (a plugin command's is its plugin's),
    /// `#` for anything else.
    var indexLetter: String {
        guard let first = name.first?.uppercased(), first.count == 1,
              let scalar = first.unicodeScalars.first, ("A" ... "Z").contains(scalar) else { return "#" }
        return first
    }
}

/// How often and how lately a command was used.
struct ClaudeCommandUsage: Equatable, Sendable {
    var count: Int
    /// Milliseconds since 1970, as Claude stores it.
    var lastUsedAt: Double

    /// The count, halved for every two weeks since the last use: what was used much and lately
    /// comes first (D8).
    func score(now: Date = .now) -> Double {
        let days = max(0, now.timeIntervalSince1970 * 1000 - lastUsedAt) / 86_400_000
        return Double(count) * pow(0.5, days / 14)
    }
}

/// Claude's commands in a workspace with Claude's own usage of them on that device.
struct ClaudeCommandListing: Sendable {
    var commands: [ClaudeCommand]
    var usage: [String: ClaudeCommandUsage]
}

/// Reads the commands Claude offers in a workspace (D1–D3): the device runs Claude headless in the
/// workspace with every hook off and asks it, through its `initialize` control request, for its
/// commands — no model call, about a second. Carried by the workspace exec RPC, so neither the
/// protocol nor the daemon knows about it.
enum ClaudeCommandReader {
    /// Separates Claude's answer from the usage block in the script's output.
    static let usageMarker = "__COFLUX_SKILL_USAGE__"

    /// Finds `claude` (the daemon's PATH, then the login shell's, then the usual install places)
    /// and hands it the one request on stdin; Claude answers and exits at EOF. Then prints the
    /// `skillUsage` block of Claude's state file, which Claude ranks its own `/` menu by (D8):
    /// that block only — the file holds much else and runs to hundreds of KB. Claude writes it
    /// pretty-printed with two-space indents, so the block runs to the next line `  }`.
    static let script = #"""
    c=$(command -v claude 2>/dev/null)
    if [ -z "$c" ] && [ -n "$SHELL" ]; then
      c=$("$SHELL" -ilc 'command -v claude' 2>/dev/null </dev/null | tail -n 1)
    fi
    if [ ! -x "$c" ]; then
      c=
      for p in "$HOME/.local/bin/claude" "$HOME/.claude/local/claude" /opt/homebrew/bin/claude /usr/local/bin/claude; do
        if [ -x "$p" ]; then c=$p; break; fi
      done
    fi
    [ -n "$c" ] || { echo 'claude not found' >&2; exit 127; }
    printf '%s\n' '{"type":"control_request","request_id":"coflux-commands","request":{"subtype":"initialize"}}' |
      "$c" -p --input-format stream-json --output-format stream-json --verbose --settings '{"disableAllHooks":true}' 2>/dev/null
    printf '\n__COFLUX_SKILL_USAGE__\n'
    sed -n '/^  "skillUsage": {/,/^  }/p' "${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json" 2>/dev/null
    exit 0
    """#

    enum Failure: Error {
        case notFound
        case unreadable
    }

    @MainActor
    static func read(client: CofluxClient, workspaceID: String) async throws -> ClaudeCommandListing {
        let result = try await client.executeInWorkspace(workspaceID: workspaceID, command: "sh", args: ["-c", script])
        guard result.ok else { throw Failure.unreadable }
        if result.exitCode == 127 { throw Failure.notFound }
        let stdout = result.stdout
        let listing = await Task.detached(priority: .userInitiated) { parse(stdout) }.value
        guard let listing else { throw Failure.unreadable }
        return listing
    }

    /// The commands in the output's `control_response` line, internal ones (`__…`) left out,
    /// sorted by name, with the usage after the marker; nil without a `control_response`.
    nonisolated static func parse(_ output: String) -> ClaudeCommandListing? {
        let parts = output.components(separatedBy: usageMarker)
        guard let commands = parseCommands(parts[0]) else { return nil }
        return ClaudeCommandListing(commands: commands, usage: parts.count > 1 ? parseUsage(parts[1]) : [:])
    }

    nonisolated private static func parseCommands(_ output: String) -> [ClaudeCommand]? {
        for line in output.split(separator: "\n") where line.contains("\"control_response\"") {
            guard let data = line.data(using: .utf8),
                  let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let envelope = record["response"] as? [String: Any],
                  let response = envelope["response"] as? [String: Any],
                  let raw = response["commands"] as? [[String: Any]]
            else { continue }
            let commands = raw.compactMap { entry -> ClaudeCommand? in
                guard let name = entry["name"] as? String, !name.isEmpty, !name.hasPrefix("__") else { return nil }
                return ClaudeCommand(
                    name: name,
                    description: (entry["description"] as? String) ?? "",
                    argumentHint: (entry["argumentHint"] as? String) ?? "",
                    builtin: (entry["builtin"] as? Bool) ?? false
                )
            }
            return commands.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return nil
    }

    /// `  "skillUsage": { … }` (maybe with a trailing comma) as an object; empty when absent or
    /// not as expected.
    nonisolated static func parseUsage(_ block: String) -> [String: ClaudeCommandUsage] {
        var text = block.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(",") { text.removeLast() }
        guard !text.isEmpty,
              let data = ("{" + text + "}").data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["skillUsage"] as? [String: Any]
        else { return [:] }
        var usage: [String: ClaudeCommandUsage] = [:]
        for (name, value) in entries {
            guard let entry = value as? [String: Any],
                  let count = (entry["usageCount"] as? NSNumber)?.intValue,
                  let last = (entry["lastUsedAt"] as? NSNumber)?.doubleValue
            else { continue }
            usage[name] = ClaudeCommandUsage(count: count, lastUsedAt: last)
        }
        return usage
    }
}

/// The commands read per workspace, kept for the app's lifetime (D5): the panel shows them at
/// once and refreshes behind them on every open. Also the built-ins picked in the panel, which
/// Claude does not count (D8), kept across launches.
@MainActor
@Observable
final class ClaudeCommandStore {
    static let shared = ClaudeCommandStore()

    enum Status: Equatable {
        case idle
        case loading
        case failed(String)
    }

    private(set) var listings: [String: ClaudeCommandListing] = [:]
    private(set) var status: [String: Status] = [:]
    /// Built-ins picked in the panel: name → [count, last use in ms].
    private(set) var builtinPicks: [String: [Double]]

    private static let picksKey = "claudeCommandBuiltinPicks"
    /// How many commands the 常用 section holds.
    static let frequentLimit = 8

    init() {
        builtinPicks = (UserDefaults.standard.dictionary(forKey: Self.picksKey) as? [String: [Double]]) ?? [:]
    }

    func refresh(client: CofluxClient, workspaceID: String) {
        guard status[workspaceID] != .loading else { return }
        status[workspaceID] = .loading
        Task {
            do {
                listings[workspaceID] = try await ClaudeCommandReader.read(client: client, workspaceID: workspaceID)
                status[workspaceID] = .idle
            } catch ClaudeCommandReader.Failure.notFound {
                status[workspaceID] = .failed("这台设备上找不到 claude")
            } catch {
                status[workspaceID] = .failed("读不到命令")
            }
        }
    }

    /// A pick in the panel: a built-in is counted here; Claude counts the rest itself once it runs.
    func recordPick(_ command: ClaudeCommand) {
        guard command.builtin else { return }
        let count = (builtinPicks[command.name]?.first ?? 0) + 1
        builtinPicks[command.name] = [count, Date.now.timeIntervalSince1970 * 1000]
        UserDefaults.standard.set(builtinPicks, forKey: Self.picksKey)
    }

    /// The most used commands of a workspace, best first: Claude's usage, and the built-ins'
    /// picks here.
    func frequent(in workspaceID: String) -> [ClaudeCommand] {
        guard let listing = listings[workspaceID] else { return [] }
        let now = Date.now
        let scored = listing.commands.compactMap { command -> (ClaudeCommand, Double)? in
            let usage: ClaudeCommandUsage? = command.builtin
                ? builtinPicks[command.name].flatMap { pick in
                    pick.count == 2 ? ClaudeCommandUsage(count: Int(pick[0]), lastUsedAt: pick[1]) : nil
                }
                : listing.usage[command.name]
            guard let score = usage?.score(now: now), score > 0.05 else { return nil }
            return (command, score)
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(Self.frequentLimit).map(\.0)
    }
}

// MARK: - The panel

/// Claude's commands for a workspace as a side panel from the trailing edge: the most used ones on
/// top (常用, like Claude's own `/` menu ranks them), then sections by first letter and, down the
/// trailing edge, a ★ A–Z strip a finger taps or slides over to jump. A tap on a command hands it
/// to `onPick`; nothing here is typed (the point is not to type).
struct ClaudeCommandPanel: View {
    let client: CofluxClient
    let workspaceID: String
    let onPick: (ClaudeCommand) -> Void
    let onClose: () -> Void

    private var store: ClaudeCommandStore { .shared }

    private var commands: [ClaudeCommand] {
        store.listings[workspaceID]?.commands ?? []
    }

    private var status: ClaudeCommandStore.Status {
        store.status[workspaceID] ?? .idle
    }

    /// The 常用 section (`★`), then the commands in sections by index letter, `#` last.
    private var sections: [(letter: String, commands: [ClaudeCommand])] {
        let grouped = Dictionary(grouping: commands, by: \.indexLetter)
        let frequent = store.frequent(in: workspaceID)
        let lettered = Self.letters.dropFirst().compactMap { letter in
            grouped[letter].map { (letter, $0) }
        }
        return (frequent.isEmpty ? [] : [(Self.frequentLetter, frequent)]) + lettered
    }

    static let frequentLetter = "★"
    static let letters: [String] = [frequentLetter] + (65 ... 90).map { String(UnicodeScalar(UInt8($0))) } + ["#"]

    var body: some View {
        VStack(spacing: 0) {
            header
            content
        }
        .background(Theme.surface)
        .onAppear { store.refresh(client: client, workspaceID: workspaceID) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Claude 命令")
                .font(Theme.Fonts.rowTitle)
                .foregroundStyle(Theme.foreground)
            if status == .loading, !commands.isEmpty {
                ProgressView()
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(Theme.Fonts.label.weight(.semibold))
                    .foregroundStyle(Theme.mutedForeground)
                    .frame(width: 32, height: 32)
                    .background(Theme.accentSurface, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var content: some View {
        if commands.isEmpty {
            VStack(spacing: 12) {
                switch status {
                case .failed(let message):
                    Text(message)
                        .font(Theme.Fonts.label)
                        .foregroundStyle(Theme.mutedForeground)
                    Button("重试") { store.refresh(client: client, workspaceID: workspaceID) }
                        .buttonStyle(.bordered)
                        .tint(Theme.foreground)
                case .loading, .idle:
                    ProgressView()
                    Text("正在读取命令…")
                        .font(Theme.Fonts.label)
                        .foregroundStyle(Theme.mutedForeground)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            list
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            HStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(sections, id: \.letter) { section in
                            Section {
                                ForEach(section.commands) { command in
                                    row(command)
                                }
                            } header: {
                                Text(section.letter == Self.frequentLetter ? "常用" : section.letter)
                                    .font(Theme.Fonts.label.weight(.semibold))
                                    .foregroundStyle(Theme.mutedForeground)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Theme.surface)
                            }
                            .id(section.letter)
                        }
                    }
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.hidden)
                IndexStrip(letters: Self.letters, present: Set(sections.map(\.letter))) { letter in
                    // A letter with no commands jumps to the next one that has some.
                    let present = Set(sections.map(\.letter))
                    let target = Self.letters.drop { $0 != letter }.first { present.contains($0) }
                        ?? sections.last?.letter
                    if let target { proxy.scrollTo(target, anchor: .top) }
                }
            }
        }
    }

    private func row(_ command: ClaudeCommand) -> some View {
        Button {
            store.recordPick(command)
            onPick(command)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("/" + command.name)
                        .font(Theme.Fonts.key)
                        .foregroundStyle(Theme.foreground)
                        .lineLimit(1)
                    if !command.argumentHint.isEmpty {
                        Text(command.argumentHint)
                            .font(Theme.Fonts.meta)
                            .foregroundStyle(Theme.mutedForeground)
                            .lineLimit(1)
                    }
                }
                if !command.description.isEmpty {
                    Text(command.description)
                        .font(Theme.Fonts.label)
                        .foregroundStyle(Theme.mutedForeground)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("填入终端")
    }
}

/// The Contacts-style index: a column of letters a finger taps or slides over; every new letter
/// under the finger calls `onSelect` with a selection haptic. Letters without commands are dimmed.
private struct IndexStrip: View {
    let letters: [String]
    let present: Set<String>
    let onSelect: (String) -> Void

    @State private var current: String?
    @State private var haptic = UISelectionFeedbackGenerator()

    /// Each letter's height at most: the column is centred when the strip is taller.
    private static let rowHeight: CGFloat = 22

    var body: some View {
        GeometryReader { proxy in
            let column = min(proxy.size.height, CGFloat(letters.count) * Self.rowHeight)
            VStack(spacing: 0) {
                ForEach(letters, id: \.self) { letter in
                    Text(letter)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(present.contains(letter) ? Theme.info : Theme.subtleForeground)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: column)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let top = (proxy.size.height - column) / 2
                        select(index: Int((value.location.y - top) / column * CGFloat(letters.count)))
                    }
                    .onEnded { _ in current = nil }
            )
        }
        .frame(width: 26)
        .accessibilityHidden(true)
    }

    private func select(index: Int) {
        let letter = letters[min(max(index, 0), letters.count - 1)]
        guard letter != current else { return }
        current = letter
        haptic.selectionChanged()
        onSelect(letter)
    }
}
