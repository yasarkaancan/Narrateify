import SwiftUI
import AppKit

/// Which lessons a user hasn't seen yet. Pure, so it's unit-tested.
enum GuideProgress {
    static let seenKey = "guideSeenVersion"

    /// Lessons introduced after `seen` and available in `current`. When the
    /// guide has never been opened (`seen == nil`) nothing is "new" — the whole
    /// guide is.
    static func newModules(_ modules: [GuideModule], seen: String?, current: String) -> [GuideModule] {
        guard let seen else { return [] }
        return modules.filter {
            UpdateChecker.isNewer($0.since, than: seen) && !UpdateChecker.isNewer($0.since, than: current)
        }
    }

    /// Open automatically on first launch after onboarding, and after an
    /// update that brings new lessons.
    static func shouldAutoOpen(_ modules: [GuideModule], seen: String?, current: String) -> Bool {
        seen == nil || !newModules(modules, seen: seen, current: current).isEmpty
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var seenVersion: String? { UserDefaults.standard.string(forKey: seenKey) }

    static var hasNew: Bool {
        !newModules(GuideModules.all, seen: seenVersion, current: currentVersion).isEmpty
    }
}

/// The Quick Guide window: a short list of lessons, newest marked "New".
@MainActor
final class GuideWindow: NSObject, NSWindowDelegate {
    static let shared = GuideWindow()
    private var window: NSWindow?

    /// Called at launch (after onboarding has been completed before).
    static func showIfNeeded() {
        guard AppState.shared.guideEnabled,
              GuideProgress.shouldAutoOpen(GuideModules.all, seen: GuideProgress.seenVersion,
                                           current: GuideProgress.currentVersion) else { return }
        shared.show()
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let fresh = GuideProgress.newModules(GuideModules.all, seen: GuideProgress.seenVersion,
                                             current: GuideProgress.currentVersion)
        let hosting = NSHostingController(rootView: GuideView(
            modules: GuideModules.all,
            newIDs: Set(fresh.map(\.id)),
            onClose: { [weak self] in self?.window?.close() },
            onTurnOff: { AppState.shared.guideEnabled = false }))
        let w = NSWindow(contentViewController: hosting)
        w.title = fresh.isEmpty ? "Narrateify Quick Guide" : "What's New in Narrateify"
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        w.makeKeyAndOrderFront(nil)
        window = w
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        UserDefaults.standard.set(GuideProgress.currentVersion, forKey: GuideProgress.seenKey)
        window = nil
        AppState.shared.objectWillChange.send()   // clear the menu's "New" dot
    }

    /// Runs a lesson's "Try it" action.
    static func perform(_ action: GuideAction) {
        let state = AppState.shared
        switch action {
        case .quickNarrate:        state.showQuickNarrate()
        case .narrateFile:         state.narrateFile()
        case .addClipboardToInbox:
            let text = NSPasteboard.general.string(forType: .string) ?? ""
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                state.status = "Copy some text or a link first"
            } else {
                state.addToInbox(text)
            }
        case .summarizeClipboard:  state.summarizeClipboard()
        case .openSettings:        state.openSettings(tab: "models")
        case .openHistory:         state.openSettings(tab: "history")
        case .openGeneralSettings: state.openSettings(tab: "general")
        case .openMenuSettings:    state.openSettings(tab: "menu")
        case .openShortcutsApp:
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
        }
    }
}

private struct GuideView: View {
    let modules: [GuideModule]
    let newIDs: Set<String>
    let onClose: () -> Void
    let onTurnOff: () -> Void
    @State private var selection: String?

    private var current: GuideModule? {
        modules.first { $0.id == selection } ?? modules.first
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
            List(modules, selection: $selection) { module in
                HStack(spacing: 8) {
                    Image(systemName: module.symbol).frame(width: 18)
                    Text(module.title).lineLimit(1)
                    Spacer(minLength: 4)
                    if newIDs.contains(module.id) {
                        Text("New")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.2)))
                    }
                }
                .tag(module.id)
            }
            .listStyle(.sidebar)
                Button("Turn Off Guide") { onTurnOff() }
                    .buttonStyle(.link)
                    .font(.caption)
                    .padding(8)
                    .help("Removes the Quick Guide. Turn it back on in Settings → General.")
            }
            .frame(width: 200)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                if let m = current {
                    Label(m.title, systemImage: m.symbol).font(.title2.weight(.semibold))
                    Text(m.summary).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(m.steps.enumerated()), id: \.offset) { i, step in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(i + 1)")
                                    .font(.caption.weight(.bold))
                                    .frame(width: 18, height: 18)
                                    .background(Circle().fill(Color.accentColor.opacity(0.18)))
                                Text(LocalizedStringKey(step))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    Spacer()
                    HStack {
                        if let action = m.tryIt {
                            Button(action.label) { GuideWindow.perform(action) }
                        }
                        Spacer()
                        if !isLast(m) {
                            Button("Skip") { onClose() }
                                .help("Close the guide. Reopen it any time from the menu.")
                        }
                        Button(isLast(m) ? "Done" : "Next") { advance(from: m) }
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 600, height: 340)
        .onAppear {
            // Start on the first new lesson after an update, else the first one.
            selection = modules.first { newIDs.contains($0.id) }?.id ?? modules.first?.id
        }
    }

    private func isLast(_ m: GuideModule) -> Bool { modules.last?.id == m.id }

    private func advance(from m: GuideModule) {
        guard let i = modules.firstIndex(of: m), i + 1 < modules.count else { onClose(); return }
        selection = modules[i + 1].id
    }
}
