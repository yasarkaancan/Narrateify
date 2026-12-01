import SwiftUI
import AppKit

/// A follow-along transcript for whatever is playing — any engine. The current
/// word (or sentence) is highlighted from the narration timeline, the view
/// scrolls along, and clicking any word seeks there. Word timing is exact for
/// ElevenLabs and Kokoro and estimated for the other engines.
@MainActor
final class TranscriptWindow: NSObject, NSWindowDelegate {
    static let shared = TranscriptWindow()
    private var window: NSWindow?

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let hosting = NSHostingController(rootView: TranscriptView().environmentObject(AppState.shared))
        let w = NSWindow(contentViewController: hosting)
        w.title = "Transcript"
        w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.setContentSize(NSSize(width: 520, height: 480))
        w.center()
        w.setFrameAutosaveName("NarrateifyTranscript")
        w.makeKeyAndOrderFront(nil)
        window = w
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

private struct TranscriptView: View {
    @EnvironmentObject var state: AppState
    @AppStorage("transcriptFollow") private var follow = true
    @AppStorage("readerSentenceHighlight") private var sentenceMode = false
    @AppStorage("readerHighlightColor") private var colorRaw = ReaderHighlightColor.accent.rawValue

    var body: some View {
        VStack(spacing: 0) {
            if let timeline = state.currentTimeline, !timeline.text.isEmpty {
                header(timeline)
                Divider()
                TranscriptTextView(timeline: timeline,
                                   time: state.audio.currentTime,
                                   sentenceMode: sentenceMode,
                                   follow: follow,
                                   tint: NSColor((ReaderHighlightColor(rawValue: colorRaw) ?? .accent).color)) { loc in
                    state.seek(toTextLocation: loc)
                }
            } else {
                ContentUnavailableView("Nothing playing",
                                       systemImage: "text.quote",
                                       description: Text("Start a narration (or play one from History) to follow along here."))
            }
            Divider()
            controls
        }
        .frame(minWidth: 380, minHeight: 300)
    }

    private func header(_ timeline: NarrationTimeline) -> some View {
        HStack(spacing: 8) {
            if !timeline.chapters.isEmpty {
                Menu {
                    ForEach(timeline.chapters) { chapter in
                        Button("\(formatDuration(chapter.start))  \(chapter.title)") { state.jump(to: chapter) }
                    }
                } label: {
                    Label(currentChapterTitle(timeline) ?? "Chapters", systemImage: "list.bullet.indent")
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            Spacer()
            Label(timeline.exactTiming ? "Exact timing" : "Estimated timing",
                  systemImage: timeline.exactTiming ? "checkmark.seal" : "wand.and.stars")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(timeline.exactTiming
                      ? "Word times come from the voice engine."
                      : "Word times are estimated from the text — close, not exact.")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func currentChapterTitle(_ timeline: NarrationTimeline) -> String? {
        timeline.chapterIndex(at: state.audio.currentTime).map { timeline.chapters[$0].title }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button { state.skipSentence(-1) } label: { Image(systemName: "backward.end.alt") }
                .help("Previous sentence")
            Button { state.audio.togglePlayPause() } label: {
                Image(systemName: state.audio.isPlaying ? "pause.fill" : "play.fill").frame(width: 16)
            }
            Button { state.skipSentence(1) } label: { Image(systemName: "forward.end.alt") }
                .help("Next sentence")
            Picker("", selection: $sentenceMode) {
                Text("Word").tag(false)
                Text("Sentence").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Toggle("Follow", isOn: $follow)
                .toggleStyle(.checkbox)
                .help("Keep the spoken text in view")
            Spacer()
            Text("\(formatDuration(state.audio.currentTime)) / \(formatDuration(state.audio.duration))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .imageScale(.large)
        .buttonStyle(.borderless)
        .padding(12)
        .disabled(!state.audio.hasAudio)
    }
}

/// NSTextView-backed so very long transcripts stay fast: the text is set once
/// and only the highlight (a temporary attribute) moves.
private struct TranscriptTextView: NSViewRepresentable {
    let timeline: NarrationTimeline
    let time: Double
    let sentenceMode: Bool
    let follow: Bool
    let tint: NSColor
    let onClick: (Int) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let text = scroll.documentView as? NSTextView else { return scroll }
        let clickable = ClickableTextView(frame: text.frame, textContainer: text.textContainer)
        clickable.autoresizingMask = text.autoresizingMask
        clickable.isVerticallyResizable = true
        clickable.isHorizontallyResizable = false
        clickable.minSize = text.minSize
        clickable.maxSize = text.maxSize
        clickable.isEditable = false
        clickable.isSelectable = true
        clickable.drawsBackground = false
        clickable.textContainerInset = NSSize(width: 16, height: 14)
        clickable.font = .systemFont(ofSize: 15)
        clickable.textColor = .labelColor
        scroll.documentView = clickable
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? ClickableTextView,
              let layout = view.layoutManager else { return }
        view.onClick = onClick
        if view.string != timeline.text {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 5
            style.paragraphSpacing = 8
            view.textStorage?.setAttributedString(NSAttributedString(string: timeline.text, attributes: [
                .font: NSFont.systemFont(ofSize: 15),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: style
            ]))
            context.coordinator.lastRange = nil
        }

        let range: NSRange?
        if sentenceMode {
            range = timeline.sentenceIndex(at: time).map(timeline.sentenceRange)
        } else {
            range = timeline.wordIndex(at: time).map(timeline.wordRange)
        }
        guard range != context.coordinator.lastRange || context.coordinator.lastTint != tint else { return }
        let full = NSRange(location: 0, length: (view.string as NSString).length)
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: full)
        if let range, NSMaxRange(range) <= full.length {
            layout.addTemporaryAttribute(.backgroundColor, value: tint.withAlphaComponent(0.35),
                                         forCharacterRange: range)
            if follow { view.scrollRangeToVisible(range) }
        }
        context.coordinator.lastRange = range
        context.coordinator.lastTint = tint
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastRange: NSRange?
        var lastTint: NSColor?
    }
}

/// A read-only text view where a single click (not a drag-select) seeks.
private final class ClickableTextView: NSTextView {
    var onClick: ((Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let start = event.locationInWindow
        super.mouseDown(with: event)   // runs the selection-tracking loop
        guard let end = window?.currentEvent?.locationInWindow,
              hypot(end.x - start.x, end.y - start.y) < 3 else { return }
        let point = convert(start, from: nil)
        let index = characterIndexForInsertion(at: point)
        guard index != NSNotFound else { return }
        setSelectedRange(NSRange(location: index, length: 0))
        onClick?(index)
    }
}
