import Foundation
import AppKit
import AVFoundation
import CoreMedia

/// Writes narrations as a single chaptered audiobook (`.m4b`): AAC audio, then
/// chapter markers via `MP4ChapterWriter` (QuickTime chapter track for Apple
/// Books/QuickTime + a Nero chapter list for VLC and most other players).
enum AudiobookExporter {
    struct Part {
        var audioURL: URL
        var title: String
        /// Chapters inside this part (seconds relative to the part's start).
        var chapters: [NarrationChapter] = []
    }

    enum ExportError: LocalizedError {
        case noAudio, writerFailed(String)
        var errorDescription: String? {
            switch self {
            case .noAudio: return "There was no audio to export."
            case .writerFailed(let m): return "Audiobook export failed: \(m)"
            }
        }
    }

    /// Chapter list for the combined book. A part with internal chapters
    /// contributes those (prefixed with the part title when there are several
    /// parts); otherwise the part itself is one chapter.
    static func chapterList(parts: [(title: String, duration: Double, chapters: [NarrationChapter])])
        -> [(title: String, start: Double)] {
        var out: [(String, Double)] = []
        var offset = 0.0
        let multi = parts.count > 1
        for part in parts {
            let inner = part.chapters.filter { $0.start < part.duration }
            if inner.isEmpty {
                out.append((part.title, offset))
            } else {
                if inner.first!.start > 1 { out.append((part.title, offset)) }
                for c in inner {
                    out.append((multi ? "\(part.title) — \(c.title)" : c.title, offset + c.start))
                }
            }
            offset += part.duration
        }
        // Drop chapters that start at (nearly) the same time; keep the later title.
        var deduped: [(String, Double)] = []
        for c in out {
            if let last = deduped.last, c.1 - last.1 < 0.5 { deduped[deduped.count - 1] = c } else { deduped.append(c) }
        }
        return deduped
    }

    static func export(parts: [Part], title: String, to destination: URL) async throws {
        guard !parts.isEmpty else { throw ExportError.noAudio }

        // 1. Stitch the parts into one timeline.
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ExportError.noAudio
        }
        var cursor = CMTime.zero
        var layout: [(title: String, duration: Double, chapters: [NarrationChapter])] = []
        for part in parts {
            let asset = AVURLAsset(url: part.audioURL)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            let duration = try await asset.load(.duration)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: cursor)
            cursor = cursor + duration
            layout.append((part.title, duration.seconds, part.chapters))
        }
        guard cursor.seconds > 0 else { throw ExportError.noAudio }
        let chapters = chapterList(parts: layout)

        // 2. Decode to PCM and re-encode as AAC.
        try? FileManager.default.removeItem(at: destination)
        let reader = try AVAssetReader(asset: composition)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1
        ])
        guard reader.canAdd(output) else { throw ExportError.writerFailed("reader") }
        reader.add(output)

        let writer = try AVAssetWriter(outputURL: destination, fileType: .m4a)
        writer.metadata = metadata(title: title)
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ])
        audioInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(audioInput) else { throw ExportError.writerFailed("audio input") }
        writer.add(audioInput)

        guard reader.startReading() else {
            throw ExportError.writerFailed(reader.error?.localizedDescription ?? "reader")
        }
        guard writer.startWriting() else {
            throw ExportError.writerFailed(writer.error?.localizedDescription ?? "writer")
        }
        writer.startSession(atSourceTime: .zero)

        while true {
            try Task.checkCancellation()
            guard audioInput.isReadyForMoreMediaData else {
                try await Task.sleep(nanoseconds: 2_000_000)
                continue
            }
            guard reader.status == .reading, let buffer = output.copyNextSampleBuffer() else { break }
            if !audioInput.append(buffer) {
                throw ExportError.writerFailed(writer.error?.localizedDescription ?? "append")
            }
        }
        if reader.status == .failed {
            throw ExportError.writerFailed(reader.error?.localizedDescription ?? "reader")
        }
        audioInput.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw ExportError.writerFailed(writer.error?.localizedDescription ?? "unknown")
        }

        // 3. Chapter markers (QuickTime chapter track + Nero list).
        if chapters.count > 1 {
            try MP4ChapterWriter.addChapters(to: destination,
                                             chapters: chapters.map { .init(title: $0.title, start: $0.start) },
                                             duration: cursor.seconds)
        }
    }

    private static func metadata(title: String) -> [AVMetadataItem] {
        func item(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let m = AVMutableMetadataItem()
            m.identifier = id
            m.value = value as NSString
            m.extendedLanguageTag = "und"
            return m
        }
        return [
            item(.commonIdentifierTitle, title),
            item(.commonIdentifierAlbumName, title),
            item(.commonIdentifierArtist, "Narrateify"),
            item(.iTunesMetadataUserGenre, "Audiobook")
        ]
    }
}

extension AppState {
    /// Ask where to save, then write the recordings as one chaptered `.m4b`.
    /// Each recording's detected sections become chapters; with several
    /// recordings, each one is also a chapter.
    func exportAudiobook(records: [NarrationRecord], title: String) {
        guard !records.isEmpty else { return }
        let panel = NSSavePanel()
        let illegal = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let safe = String(title.unicodeScalars.filter { !illegal.contains($0) }.prefix(80))
        panel.nameFieldStringValue = (safe.isEmpty ? "Narrateify Audiobook" : safe) + ".m4b"
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        let parts = records.map { record in
            AudiobookExporter.Part(audioURL: history.fileURL(for: record),
                                   title: record.displayTitle,
                                   chapters: history.timeline(for: record)?.chapters ?? [])
        }
        status = "Exporting audiobook…"
        Task {
            do {
                try await AudiobookExporter.export(parts: parts, title: title, to: dest)
                self.status = "Exported “\(dest.lastPathComponent)”"
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                self.status = error.localizedDescription
            }
        }
    }
}
