import SwiftUI

/// The small panel shown when clicking the menu bar icon.
struct MenuContent: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "waveform")
                Text("Narrateify").font(.headline)
            }
            Text(state.status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            if state.audio.hasAudio {
                Divider().padding(.vertical, 2)
                PlayerControls().environmentObject(state)
            }

            if let record = state.history.continueListening, record.id != state.nowPlayingRecordID {
                Divider().padding(.vertical, 2)
                ContinueListeningRow(record: record).environmentObject(state)
            }

            Divider().padding(.vertical, 2)

            Button { state.narrateSelection() } label: {
                Label("Narrate Selected Text", systemImage: "text.cursor")
            }
            .keyboardShortcut("r", modifiers: [.control, .option])

            Button { state.narrateScreenshot() } label: {
                Label("Narrate Screenshot", systemImage: "camera.viewfinder")
            }
            .keyboardShortcut("s", modifiers: [.control, .option])

            Button { state.narrateClipboard() } label: {
                Label("Narrate Clipboard Text", systemImage: "doc.on.clipboard")
            }
            .keyboardShortcut("v", modifiers: [.control, .option])

            Button { state.showQuickNarrate() } label: {
                Label("Quick Narrate…", systemImage: "text.bubble")
            }
            .keyboardShortcut("n", modifiers: [.control, .option])

            Button {
                // Let the menu close and focus return to the previous app.
                NSApp.keyWindow?.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    state.readFromHere(usePointer: false)
                }
            } label: {
                Label("Read From Cursor", systemImage: "text.insert")
            }
            .help("Reads from the text cursor to the end. Use ⌃⌥F to read from the text under the mouse pointer.")

            Button { state.summarizeClipboard() } label: {
                Label("Summarize Clipboard", systemImage: "text.badge.star")
            }
            .help("Speaks a short summary of the copied text or link (uses your OpenAI key)")

            Button { state.readClipboardHighlighted() } label: {
                Label("Read Clipboard (Highlighted)", systemImage: "text.line.first.and.arrowtriangle.forward")
            }

            Button { state.narrateFile() } label: {
                Label("Narrate File…", systemImage: "doc.text")
            }

            if !state.queue.isEmpty {
                QueueSection().environmentObject(state)
            }

            if !state.inbox.items.isEmpty {
                InboxSection().environmentObject(state)
            }

            SleepTimerMenu().environmentObject(state)

            Button { state.stop() } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .keyboardShortcut("x", modifiers: [.control, .option])
            // Also allow cancelling an in-progress synthesis (no audio yet).
            .disabled(!state.audio.hasAudio && !state.isSynthesizing && state.queue.isEmpty)

            Divider().padding(.vertical, 2)

            // Accessory (LSUIElement) apps don't activate on their own, so the
            // Settings window would otherwise open hidden behind other apps —
            // activate alongside SettingsLink so it comes to the front. When the
            // window is already open, highlight the row and point back to it.
            SettingsLink {
                Label(state.settingsWindowOpen ? "Settings (open)" : "Settings…",
                      systemImage: state.settingsWindowOpen ? "gearshape.fill" : "gearshape")
            }
            .buttonStyle(MenuRowButtonStyle(highlighted: state.settingsWindowOpen))
            .simultaneousGesture(TapGesture().onEnded {
                NSApp.activate(ignoringOtherApps: true)
            })
            .animation(.snappy, value: state.settingsWindowOpen)

            Button(role: .destructive) {
                NSApplication.shared.terminate(nil)
            } label: {
                Label("Quit", systemImage: "power")
            }
            .buttonStyle(MenuRowButtonStyle(destructive: true))
            .keyboardShortcut("q")
        }
        .buttonStyle(MenuRowButtonStyle())
        .padding(12)
        .frame(width: 270)
    }
}

/// A menu-row button that highlights on hover (and can stay highlighted, e.g.
/// to indicate the Settings window is already open). Gives the otherwise-static
/// menu-bar panel some life.
struct MenuRowButtonStyle: ButtonStyle {
    var highlighted = false
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        MenuRow(configuration: configuration, highlighted: highlighted, destructive: destructive)
    }

    private struct MenuRow: View {
        let configuration: Configuration
        let highlighted: Bool
        let destructive: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let tint: Color = destructive ? .red : .accentColor
            let fill = hovering ? 0.22 : (highlighted ? 0.13 : 0.0)
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .foregroundStyle(destructive && hovering ? Color.red : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(tint.opacity(isEnabled ? fill : 0))
                )
                .contentShape(Rectangle())
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { if isEnabled { hovering = $0 } }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
        }
    }
}

/// The reading queue: each waiting item with reorder (▲▼) and remove (✕)
/// controls, plus a Clear-all action.
struct QueueSection: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Label("Queue: \(state.queue.count) waiting", systemImage: "list.bullet")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { state.clearQueue() }
                    .buttonStyle(.borderless).font(.caption)
            }
            ForEach(Array(state.queue.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Button { state.moveQueue(from: [index], to: index - 1) } label: {
                        Image(systemName: "arrow.up")
                    }
                    .disabled(index == 0)
                    Button { state.moveQueue(from: [index], to: index + 2) } label: {
                        Image(systemName: "arrow.down")
                    }
                    .disabled(index == state.queue.count - 1)
                    Button { state.removeFromQueue(item) } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
    }
}

/// A menu to set a sleep timer (auto-pause after N minutes). Shows the remaining
/// time once armed.
struct SleepTimerMenu: View {
    @EnvironmentObject var state: AppState
    private let options = [5, 10, 15, 30, 45, 60]

    var body: some View {
        Menu {
            if state.sleepTimerEnds != nil {
                Button("Turn Off") { state.cancelSleepTimer() }
                Divider()
            }
            ForEach(options, id: \.self) { m in
                Button("\(m) minutes") { state.startSleepTimer(minutes: m) }
            }
        } label: {
            Label(sleepLabel, systemImage: "moon.zzz")
        }
        .menuStyle(.borderlessButton)
    }

    private var sleepLabel: String {
        guard let ends = state.sleepTimerEnds else { return "Sleep Timer" }
        let remaining = max(0, Int(ends.timeIntervalSinceNow.rounded()))
        return "Sleep Timer — \(remaining / 60)m \(remaining % 60)s left"
    }
}

/// Transport controls for the current narration: scrub, play/pause, ±5s.
struct PlayerControls: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { state.audio.currentTime },
                    set: { state.audio.seek(to: $0) }
                ),
                in: 0...max(state.audio.duration, 0.01)
            )

            HStack {
                Text(formatDuration(state.audio.currentTime))
                Spacer()
                Text(formatDuration(state.audio.duration))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            HStack(spacing: 13) {
                Button { state.skipSentence(-1) } label: {
                    Image(systemName: "backward.end.alt")
                }
                .help("Previous sentence (⌃⌥[)")
                Button { state.audio.skip(by: -5) } label: {
                    Image(systemName: "gobackward.5")
                }
                Button { state.audio.togglePlayPause() } label: {
                    Image(systemName: state.audio.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 18)
                }
                Button { state.audio.skip(by: 5) } label: {
                    Image(systemName: "goforward.5")
                }
                Button { state.skipSentence(1) } label: {
                    Image(systemName: "forward.end.alt")
                }
                .help("Next sentence (⌃⌥])")
                Spacer()
                if let chapters = state.currentTimeline?.chapters, !chapters.isEmpty {
                    ChaptersMenu(chapters: chapters).environmentObject(state)
                }
                Button { TranscriptWindow.shared.show() } label: {
                    Image(systemName: "text.quote")
                }
                .help("Follow along in the transcript")
                .disabled(state.currentTimeline == nil)
                SpeedMenu().environmentObject(state)
            }
            .imageScale(.large)
            .buttonStyle(.borderless)
            .padding(.top, 2)
        }
    }
}

/// A compact menu to pick playback speed (0.75×–2×). Applies live to the player.
struct SpeedMenu: View {
    @EnvironmentObject var state: AppState
    private let rates: [Float] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    var body: some View {
        Menu {
            ForEach(rates, id: \.self) { r in
                Button {
                    state.audio.rate = r
                } label: {
                    Label(format(r), systemImage: state.audio.rate == r ? "checkmark" : "")
                }
            }
        } label: {
            Text(format(state.audio.rate))
                .font(.caption.monospacedDigit())
                .frame(minWidth: 34)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Playback speed")
    }

    private func format(_ r: Float) -> String {
        // %g trims trailing zeros without rounding (1.25 → "1.25", not "1.2").
        String(format: "%g×", r)
    }
}


/// "Continue: <title> — 12:34 left" — resumes the last part-listened recording.
struct ContinueListeningRow: View {
    @EnvironmentObject var state: AppState
    let record: NarrationRecord

    var body: some View {
        Button { state.continueListening() } label: {
            VStack(alignment: .leading, spacing: 3) {
                Label("Continue Listening", systemImage: "play.circle")
                Text(record.displayTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let progress = record.progress {
                    ProgressView(value: progress)
                        .controlSize(.mini)
                    Text("\(formatDuration(record.duration - (record.position ?? 0))) left")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}

/// Jump to a chapter/section of the current narration.
struct ChaptersMenu: View {
    @EnvironmentObject var state: AppState
    let chapters: [NarrationChapter]

    var body: some View {
        let current = state.currentTimeline?.chapterIndex(at: state.audio.currentTime)
        Menu {
            Button("Previous Section") { state.skipChapter(-1) }
            Button("Next Section") { state.skipChapter(1) }
            Divider()
            ForEach(Array(chapters.enumerated()), id: \.element.id) { i, chapter in
                Button {
                    state.jump(to: chapter)
                } label: {
                    if i == current {
                        Label("\(formatDuration(chapter.start))  \(chapter.title)",
                              systemImage: "speaker.wave.2.fill")
                    } else {
                        Text("\(formatDuration(chapter.start))  \(chapter.title)")
                    }
                }
            }
        } label: {
            Image(systemName: "list.bullet.indent")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Sections")
    }
}

/// Saved-for-later items: play one, play all, or remove.
struct InboxSection: View {
    @EnvironmentObject var state: AppState
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                    Label("Inbox: \(state.inbox.items.count)", systemImage: expanded ? "tray.full.fill" : "tray.full")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                Spacer()
                Button("Play All") { state.playAllInbox() }
                    .buttonStyle(.borderless).font(.caption)
            }
            if expanded {
                ForEach(state.inbox.items) { item in
                    HStack(spacing: 6) {
                        statusIcon(item)
                        Text(item.title)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(item.error ?? item.sourceURL?.absoluteString ?? item.title)
                        Spacer(minLength: 4)
                        Button { state.playInboxItem(item) } label: {
                            Image(systemName: "play.fill")
                        }
                        Button { state.inbox.remove(item.id) } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func statusIcon(_ item: InboxItem) -> some View {
        if state.inbox.preparingID == item.id {
            ProgressView().controlSize(.mini).frame(width: 12)
        } else if item.error != nil {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).frame(width: 12)
        } else if state.isPrepared(item) {
            Image(systemName: "bolt.fill").foregroundStyle(.green).frame(width: 12)
                .help("Ready — plays instantly")
        } else {
            Image(systemName: "circle.dotted").frame(width: 12)
        }
    }
}
