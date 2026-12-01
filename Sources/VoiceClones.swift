import Foundation
import AVFoundation
import AppKit

/// A reference recording Chatterbox can imitate (zero-shot voice cloning).
struct VoiceClone: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var fileName: String
    var createdAt = Date()
    var duration: TimeInterval = 0
}

/// Stores voice-clone reference clips under `~/.narrateify/voices` (outside the
/// Chatterbox install, so uninstalling the model keeps your voices). The local
/// Chatterbox server only accepts reference clips from this directory.
@MainActor
final class VoiceCloneStore: NSObject, ObservableObject, AVAudioRecorderDelegate {
    @Published private(set) var clones: [VoiceClone] = []
    @Published private(set) var isRecording = false
    @Published private(set) var recordingElapsed: TimeInterval = 0
    @Published var message = ""

    /// Reference clips work best at 10–20 s of clean speech.
    static let recordingLength: TimeInterval = 15

    nonisolated static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".narrateify/voices", isDirectory: true)
    }
    private var indexURL: URL { Self.directory.appendingPathComponent("voices.json") }

    private var recorder: AVAudioRecorder?
    private var recordingName = ""
    private var tick: Timer?

    override init() {
        super.init()
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([VoiceClone].self, from: data) {
            clones = decoded.filter { FileManager.default.fileExists(atPath: url(for: $0).path) }
        }
    }

    func clone(id: String) -> VoiceClone? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        return clones.first { $0.id == uuid }
    }

    func url(for clone: VoiceClone) -> URL {
        Self.directory.appendingPathComponent(clone.fileName)
    }

    // MARK: Import

    /// Converts any audio file AVFoundation can read into a mono WAV clip
    /// (trimmed to 30 s) and adds it.
    @discardableResult
    func importClip(from source: URL, name: String) throws -> VoiceClone {
        let input = try AVAudioFile(forReading: source)
        let maxFrames = AVAudioFrameCount(min(Double(input.length), input.processingFormat.sampleRate * 30))
        guard maxFrames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: maxFrames) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try input.read(into: buffer, frameCount: maxFrames)

        let id = UUID()
        let fileName = "\(id.uuidString).wav"
        let dest = Self.directory.appendingPathComponent(fileName)
        try autoreleasepool {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: input.processingFormat.sampleRate,
                AVNumberOfChannelsKey: input.processingFormat.channelCount,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false
            ]
            let out = try AVAudioFile(forWriting: dest, settings: settings,
                                      commonFormat: input.processingFormat.commonFormat,
                                      interleaved: input.processingFormat.isInterleaved)
            try out.write(from: buffer)
        }
        let clone = VoiceClone(id: id, name: name, fileName: fileName,
                               duration: Double(maxFrames) / input.processingFormat.sampleRate)
        clones.append(clone)
        persist()
        return clone
    }

    func importWithPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let clone = try importClip(from: url, name: url.deletingPathExtension().lastPathComponent)
            message = "Added “\(clone.name)”."
        } catch {
            message = "Couldn't read that audio file: \(error.localizedDescription)"
        }
    }

    // MARK: Record

    /// Records `recordingLength` seconds from the microphone.
    func startRecording(name: String) {
        guard !isRecording else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            beginRecording(name: name)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in
                    if granted { self.beginRecording(name: name) }
                    else { self.message = "Microphone access was denied." }
                }
            }
        default:
            message = "Allow microphone access in System Settings → Privacy & Security → Microphone."
        }
    }

    private func beginRecording(name: String) {
        let id = UUID()
        let url = Self.directory.appendingPathComponent("\(id.uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 24_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false
        ]
        do {
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.delegate = self
            guard r.record(forDuration: Self.recordingLength) else {
                message = "Couldn't start recording."
                return
            }
            recorder = r
            recordingName = name.isEmpty ? "My voice" : name
            isRecording = true
            recordingElapsed = 0
            message = "Recording — read any text aloud in your normal voice…"
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let r = self.recorder else { return }
                    self.recordingElapsed = r.currentTime
                }
            }
            RunLoop.main.add(t, forMode: .common)
            tick = t
        } catch {
            message = "Couldn't start recording: \(error.localizedDescription)"
        }
    }

    func stopRecording() {
        recorder?.stop()
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let url = recorder.url
        Task { @MainActor in
            self.tick?.invalidate()
            self.tick = nil
            self.isRecording = false
            self.recorder = nil
            let duration = (try? AVAudioPlayer(contentsOf: url))?.duration ?? 0
            guard flag, duration >= 3 else {
                try? FileManager.default.removeItem(at: url)
                self.message = "Recording too short — try again (at least 3 seconds)."
                return
            }
            let clone = VoiceClone(name: self.recordingName, fileName: url.lastPathComponent, duration: duration)
            self.clones.append(clone)
            self.persist()
            self.message = "Saved “\(clone.name)” (\(Int(duration)) s)."
        }
    }

    // MARK: Manage

    func rename(_ clone: VoiceClone, to name: String) {
        guard let i = clones.firstIndex(of: clone) else { return }
        clones[i].name = name
        persist()
    }

    func delete(_ clone: VoiceClone) {
        try? FileManager.default.removeItem(at: url(for: clone))
        clones.removeAll { $0.id == clone.id }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(clones) else { return }
        try? data.write(to: indexURL)
    }
}
