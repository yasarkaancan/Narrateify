import SwiftUI

/// Everything that can appear in the menu-bar panel. The player controls and
/// the status line at the top are fixed; everything below is user-arranged in
/// Settings → Menu.
///
/// Adding an item: add a case, give it a title/symbol, render it in
/// `MenuContent.row(for:)`, and add it to `defaultLayout` if it should appear
/// out of the box (existing customized menus pick new default items up too).
enum MenuItemKind: String, CaseIterable, Codable, Identifiable {
    case continueListening
    case narrateSelection
    case narrateScreenshot
    case narrateClipboard
    case quickNarrate
    case readFromCursor
    case summarizeClipboard
    case readClipboardHighlighted
    case narrateFile
    case queue
    case inbox
    case sleepTimer
    case stop
    case quickGuide
    case settings
    case quit
    case separator
    // Available, but not in the default menu.
    case readArticleFromClipboard
    case addClipboardToInbox
    case playPause
    case openTranscript
    case openHistory
    case clipboardWatch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .continueListening:        return "Continue Listening"
        case .narrateSelection:         return "Narrate Selected Text"
        case .narrateScreenshot:        return "Narrate Screenshot"
        case .narrateClipboard:         return "Narrate Clipboard Text"
        case .quickNarrate:             return "Quick Narrate…"
        case .readFromCursor:           return "Read From Cursor"
        case .summarizeClipboard:       return "Summarize Clipboard"
        case .readClipboardHighlighted: return "Read Clipboard (Highlighted)"
        case .narrateFile:              return "Narrate File…"
        case .queue:                    return "Reading Queue"
        case .inbox:                    return "Inbox"
        case .sleepTimer:               return "Sleep Timer"
        case .stop:                     return "Stop"
        case .quickGuide:               return "Quick Guide"
        case .settings:                 return "Settings…"
        case .quit:                     return "Quit"
        case .separator:                return "Divider"
        case .readArticleFromClipboard: return "Read Article from Copied Link"
        case .addClipboardToInbox:      return "Add Clipboard to Inbox"
        case .playPause:                return "Play / Pause"
        case .openTranscript:           return "Transcript"
        case .openHistory:              return "History…"
        case .clipboardWatch:           return "Auto-Narrate Clipboard"
        }
    }

    var symbol: String {
        switch self {
        case .continueListening:        return "play.circle"
        case .narrateSelection:         return "text.cursor"
        case .narrateScreenshot:        return "camera.viewfinder"
        case .narrateClipboard:         return "doc.on.clipboard"
        case .quickNarrate:             return "text.bubble"
        case .readFromCursor:           return "text.insert"
        case .summarizeClipboard:       return "text.badge.star"
        case .readClipboardHighlighted: return "text.line.first.and.arrowtriangle.forward"
        case .narrateFile:              return "doc.text"
        case .queue:                    return "list.bullet"
        case .inbox:                    return "tray.full"
        case .sleepTimer:               return "moon.zzz"
        case .stop:                     return "stop.fill"
        case .quickGuide:               return "book.circle"
        case .settings:                 return "gearshape"
        case .quit:                     return "power"
        case .separator:                return "minus"
        case .readArticleFromClipboard: return "safari"
        case .addClipboardToInbox:      return "tray.and.arrow.down"
        case .playPause:                return "playpause"
        case .openTranscript:           return "text.quote"
        case .openHistory:              return "clock"
        case .clipboardWatch:           return "eye"
        }
    }

    /// When the item only shows up in certain situations.
    var note: String? {
        switch self {
        case .continueListening: return "Shown when a recording was left part-way"
        case .queue:             return "Shown when items are queued"
        case .inbox:             return "Shown when the Inbox has items"
        case .openTranscript:    return "Enabled while something is loaded"
        default:                 return nil
        }
    }

    /// Settings and Quit can be moved but never removed, so the menu can't
    /// lock you out.
    var isLocked: Bool { self == .settings || self == .quit }
}

enum MenuLayout {
    static let defaultLayout: [MenuItemKind] = [
        .continueListening, .separator,
        .narrateSelection, .narrateScreenshot, .narrateClipboard, .quickNarrate,
        .readFromCursor, .summarizeClipboard, .readClipboardHighlighted, .narrateFile,
        .queue, .inbox, .sleepTimer, .stop, .separator,
        .quickGuide, .settings, .quit
    ]

    /// Rebuilds a saved layout: drops unknown/duplicate items, adds default
    /// items introduced after it was saved (`known` = the item set that existed
    /// then), and makes sure the locked items are present.
    static func sanitize(saved: [String]?, known: [String]?) -> [MenuItemKind] {
        guard let saved else { return defaultLayout }
        var seen = Set<MenuItemKind>()
        var layout: [MenuItemKind] = []
        for raw in saved {
            guard let kind = MenuItemKind(rawValue: raw) else { continue }
            if kind != .separator {
                guard seen.insert(kind).inserted else { continue }
            }
            layout.append(kind)
        }
        if let known {
            let knownSet = Set(known)
            for kind in defaultLayout where kind != .separator && !knownSet.contains(kind.rawValue)
                && !layout.contains(kind) {
                let anchor = layout.firstIndex(of: .settings) ?? layout.count
                layout.insert(kind, at: anchor)
            }
        }
        for locked in [MenuItemKind.settings, .quit] where !layout.contains(locked) {
            layout.append(locked)
        }
        return layout
    }

    /// A layout position with a stable identity: the item's own name, or a
    /// numbered divider. Views key rows by this (not by index), so per-row
    /// state like the Inbox's expanded flag or hover highlights stays with its
    /// row when conditional rows above it appear or disappear.
    struct Entry: Identifiable, Equatable {
        let id: String
        let kind: MenuItemKind
    }

    static func entries(_ items: [MenuItemKind]) -> [Entry] {
        var dividers = 0
        return items.map { kind in
            guard kind == .separator else { return Entry(id: kind.rawValue, kind: kind) }
            dividers += 1
            return Entry(id: "separator-\(dividers)", kind: kind)
        }
    }

    /// Removes leading, trailing, and doubled dividers (e.g. around hidden
    /// conditional items).
    static func collapseSeparators(_ items: [MenuItemKind]) -> [MenuItemKind] {
        var out: [MenuItemKind] = []
        for item in items {
            if item == .separator, out.isEmpty || out.last == .separator { continue }
            out.append(item)
        }
        while out.last == .separator { out.removeLast() }
        return out
    }
}

// MARK: - Settings → Menu

struct MenuLayoutEditor: View {
    @EnvironmentObject var state: AppState

    private var available: [MenuItemKind] {
        MenuItemKind.allCases.filter { $0 == .separator || !state.menuLayout.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            List {
                ForEach(MenuLayout.entries(state.menuLayout)) { entry in
                    row(entry)
                }
                .onMove { from, to in state.menuLayout.move(fromOffsets: from, toOffset: to) }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))

            HStack {
                Menu {
                    ForEach(available) { kind in
                        Button {
                            withAnimation(.snappy) { add(kind) }
                        } label: {
                            Label(kind.title, systemImage: kind.symbol)
                        }
                    }
                } label: {
                    Label("Add Item", systemImage: "plus")
                }
                .fixedSize()
                Spacer()
                Button("Reset to Default") {
                    withAnimation(.snappy) { state.menuLayout = MenuLayout.defaultLayout }
                }
                .disabled(state.menuLayout == MenuLayout.defaultLayout)
            }

            Text("Drag to reorder, remove what you don't use, and add extra actions. "
                 + "Settings and Quit always stay so you can't lock yourself out; the player "
                 + "and status line always appear at the top.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
    }

    @ViewBuilder
    private func row(_ entry: MenuLayout.Entry) -> some View {
        let kind = entry.kind
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
            if kind == .separator {
                Rectangle().fill(.quaternary).frame(height: 1).frame(maxWidth: 120)
                Text("Divider").font(.caption).foregroundStyle(.secondary)
            } else {
                Image(systemName: kind.symbol).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(kind.title)
                    if kind == .quickGuide, !state.guideEnabled {
                        Text("Hidden — the Quick Guide is turned off (Settings → General)")
                            .font(.caption2).foregroundStyle(.orange)
                    } else if let note = kind.note {
                        Text(note).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            if kind.isLocked {
                Image(systemName: "lock.fill").foregroundStyle(.tertiary).help("Always in the menu")
            } else {
                Button {
                    withAnimation(.snappy) { remove(entry) }
                } label: {
                    Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .help("Remove from the menu")
            }
        }
    }

    /// Removes by identity, looked up at click time — an index captured when
    /// the row was drawn can be stale (fast clicks during the animation).
    private func remove(_ entry: MenuLayout.Entry) {
        guard let i = MenuLayout.entries(state.menuLayout).firstIndex(where: { $0.id == entry.id }),
              !state.menuLayout[i].isLocked else { return }
        state.menuLayout.remove(at: i)
    }

    /// New items go just above Settings.
    private func add(_ kind: MenuItemKind) {
        let anchor = state.menuLayout.firstIndex(of: .settings) ?? state.menuLayout.count
        state.menuLayout.insert(kind, at: anchor)
    }
}
