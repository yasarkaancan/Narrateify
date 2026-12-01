import Foundation

/// Adds chapter markers to an existing MP4/M4A/M4B file by editing its atoms:
///
/// • a **chapter track** (a disabled timed-text track referenced from the
///   audio track via `tref/chap`) — what Apple Books, QuickTime, and
///   AVFoundation read;
/// • a Nero **`chpl`** list in `moov/udta` — what VLC, ffmpeg-based players,
///   and many Android audiobook apps read.
///
/// (AVAssetWriter's own chapter-track path rejects every text format
/// description on current macOS, so the track is assembled here instead.)
///
/// The audio samples are never re-encoded: top-level atoms are copied as-is,
/// a small `mdat` with the chapter titles is appended, and the rewritten
/// `moov` goes last, with the audio chunk offsets adjusted if it moved.
enum MP4ChapterWriter {
    enum WriterError: LocalizedError {
        case malformed(String)
        var errorDescription: String? {
            switch self { case .malformed(let m): return "Couldn't add chapters (\(m))." }
        }
    }

    struct Chapter: Equatable {
        var title: String
        var start: Double
    }

    // MARK: Atom tree

    final class Atom {
        var type: String
        var payload: Data          // leaf payload (after the 8-byte header)
        var children: [Atom]?      // container children (payload unused)

        init(_ type: String, payload: Data = Data(), children: [Atom]? = nil) {
            self.type = type
            self.payload = payload
            self.children = children
        }

        func child(_ type: String) -> Atom? { children?.first { $0.type == type } }

        func serialized() -> Data {
            let body: Data
            if let children { body = children.reduce(into: Data()) { $0.append($1.serialized()) } }
            else { body = payload }
            var out = Data()
            out.appendBE32(UInt32(body.count + 8))
            out.append(contentsOf: Array(type.utf8.prefix(4)))
            out.append(body)
            return out
        }
    }

    static let containers: Set<String> = ["moov", "trak", "mdia", "minf", "stbl", "udta", "edts", "dinf", "tref"]

    static func parse(_ data: Data) throws -> [Atom] {
        let bytes = [UInt8](data)
        var atoms: [Atom] = []
        var pos = 0
        while pos + 8 <= bytes.count {
            var size = Int(be32(bytes, pos))
            let type = String(bytes: bytes[(pos + 4)..<(pos + 8)], encoding: .isoLatin1) ?? "????"
            var header = 8
            if size == 1 {
                guard pos + 16 <= bytes.count else { throw WriterError.malformed("short atom") }
                size = Int(be64(bytes, pos + 8))
                header = 16
            } else if size == 0 {
                size = bytes.count - pos
            }
            guard size >= header, pos + size <= bytes.count else { throw WriterError.malformed("atom \(type)") }
            let body = Data(bytes[(pos + header)..<(pos + size)])
            if containers.contains(type) {
                atoms.append(Atom(type, children: try parse(body)))
            } else {
                atoms.append(Atom(type, payload: body))
            }
            pos += size
        }
        return atoms
    }

    // MARK: Entry point

    static func addChapters(to url: URL, chapters input: [Chapter], duration: Double) throws {
        let chapters = input.filter { $0.start < duration }
        guard chapters.count > 1, duration > 0 else { return }

        // 1. Map the top-level atoms without loading the audio data.
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        let fileSize = try reader.seekToEnd()
        var top: [(type: String, offset: UInt64, size: UInt64)] = []
        var pos: UInt64 = 0
        while pos + 8 <= fileSize {
            try reader.seek(toOffset: pos)
            let h = [UInt8](reader.readData(ofLength: 16))
            guard h.count >= 8 else { break }
            var size = UInt64(be32(h, 0))
            let type = String(bytes: h[4..<8], encoding: .isoLatin1) ?? "????"
            if size == 1, h.count >= 16 { size = be64(h, 8) } else if size == 0 { size = fileSize - pos }
            guard size >= 8, pos + size <= fileSize else { throw WriterError.malformed("top-level \(type)") }
            top.append((type, pos, size))
            pos += size
        }
        guard let moovEntry = top.first(where: { $0.type == "moov" }) else { throw WriterError.malformed("no moov") }
        try reader.seek(toOffset: moovEntry.offset)
        let moovData = reader.readData(ofLength: Int(moovEntry.size))
        guard let moov = try parse(moovData).first, moov.type == "moov" else { throw WriterError.malformed("moov") }

        // 2. New layout: other atoms in order, then chapter mdat, then moov.
        let others = top.filter { $0.type != "moov" }
        var newStart: [UInt64: UInt64] = [:]
        var cursor: UInt64 = 0
        for atom in others { newStart[atom.offset] = cursor; cursor += atom.size }
        let samples = chapters.map(sampleData)
        let chapterMdatOffset = cursor
        let chapterDataOffset = chapterMdatOffset + 8

        // Re-point existing chunk offsets if their data moved.
        func relocate(_ offset: UInt64) -> UInt64 {
            for atom in others where offset >= atom.offset && offset < atom.offset + atom.size {
                return offset - atom.offset + (newStart[atom.offset] ?? atom.offset)
            }
            return offset
        }
        for trak in moov.children?.filter({ $0.type == "trak" }) ?? [] {
            guard let stbl = trak.child("mdia")?.child("minf")?.child("stbl") else { continue }
            if let stco = stbl.child("stco") { stco.payload = rewriteOffsets(stco.payload, wide: false, relocate) }
            if let co64 = stbl.child("co64") { co64.payload = rewriteOffsets(co64.payload, wide: true, relocate) }
        }

        // 3. Track IDs, timescales.
        guard let mvhd = moov.child("mvhd") else { throw WriterError.malformed("mvhd") }
        var mv = [UInt8](mvhd.payload)
        let mvVersion = mv.first ?? 0
        let movieTimescale = be32(mv, mvVersion == 1 ? 20 : 12)
        guard mv.count >= 4 else { throw WriterError.malformed("mvhd size") }
        let nextIDOffset = mv.count - 4
        let traks = moov.children?.filter { $0.type == "trak" } ?? []
        // next_track_ID may be 0xFFFFFFFF ("unknown"); derive a free ID instead.
        let usedIDs = traks.compactMap { trackID(of: $0) }
        let declared = be32(mv, nextIDOffset)
        let chapterTrackID = declared > 0 && declared < UInt32.max && !usedIDs.contains(declared)
            ? declared : (usedIDs.max() ?? 1) &+ 1
        putBE32(&mv, nextIDOffset, chapterTrackID &+ 1)
        mvhd.payload = Data(mv)

        guard let audio = traks.first(where: { handler(of: $0) == "soun" }) ?? traks.first else {
            throw WriterError.malformed("no audio track")
        }

        // 4. Chapter track + reference from the audio track.
        let trak = chapterTrack(id: chapterTrackID, chapters: chapters, sampleSizes: samples.map(\.count),
                                dataOffset: chapterDataOffset, duration: duration, movieTimescale: movieTimescale)
        if let index = moov.children?.lastIndex(where: { $0.type == "trak" }) {
            moov.children?.insert(trak, at: index + 1)
        }
        var chap = Data(); chap.appendBE32(chapterTrackID)
        let tref: Atom
        if let existing = audio.child("tref") {
            tref = existing
        } else {
            tref = Atom("tref", children: [])
            var kids = audio.children ?? []
            let at = (kids.firstIndex { $0.type == "tkhd" } ?? -1) + 1
            kids.insert(tref, at: min(at, kids.count))
            audio.children = kids
        }
        tref.children?.removeAll { $0.type == "chap" }
        tref.children?.append(Atom("chap", payload: chap))

        // 5. Nero chapter list.
        let udta: Atom
        if let existing = moov.child("udta") {
            udta = existing
        } else {
            udta = Atom("udta", children: [])
            moov.children = (moov.children ?? []) + [udta]
        }
        udta.children?.removeAll { $0.type == "chpl" }
        udta.children?.append(Atom("chpl", payload: neroChapters(Array(chapters.prefix(255)))))

        // 6. Write the new file next to the old one, then swap.
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).chapters-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let writer = try FileHandle(forWritingTo: tmp)
        do {
            for atom in others {
                try reader.seek(toOffset: atom.offset)
                var remaining = atom.size
                while remaining > 0 {
                    let n = Int(min(remaining, 4 << 20))
                    let chunk = reader.readData(ofLength: n)
                    guard !chunk.isEmpty else { throw WriterError.malformed("short read") }
                    try writer.write(contentsOf: chunk)
                    remaining -= UInt64(chunk.count)
                }
            }
            var mdat = Data()
            mdat.appendBE32(UInt32(8 + samples.reduce(0) { $0 + $1.count }))
            mdat.append(contentsOf: Array("mdat".utf8))
            for s in samples { mdat.append(s) }
            try writer.write(contentsOf: mdat)
            try writer.write(contentsOf: moov.serialized())
            try writer.close()
        } catch {
            try? writer.close()
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    // MARK: Builders

    /// UTF-8 bytes of `s`, cut at a character boundary to fit `limit` bytes.
    static func utf8Prefix(_ s: String, limit: Int) -> [UInt8] {
        var out: [UInt8] = []
        for ch in s {
            let bytes = Array(String(ch).utf8)
            if out.count + bytes.count > limit { break }
            out += bytes
        }
        return out
    }

    /// Timed-text sample: 16-bit length + UTF-8 text.
    static func sampleData(_ chapter: Chapter) -> Data {
        let utf8 = utf8Prefix(chapter.title, limit: 1000)
        var d = Data()
        d.appendBE16(UInt16(utf8.count))
        d.append(contentsOf: utf8)
        return d
    }

    static func neroChapters(_ chapters: [Chapter]) -> Data {
        var d = Data()
        d.appendBE32(0x0100_0000)                 // version 1, flags 0
        d.appendBE32(0)                           // reserved
        d.append(UInt8(chapters.count))
        for c in chapters {
            d.appendBE64(UInt64(max(c.start, 0) * 10_000_000))   // 100 ns units
            let title = utf8Prefix(c.title, limit: 255)
            d.append(UInt8(title.count))
            d.append(contentsOf: title)
        }
        return d
    }

    static func chapterTrack(id: UInt32, chapters: [Chapter], sampleSizes: [Int], dataOffset: UInt64,
                             duration: Double, movieTimescale: UInt32) -> Atom {
        let mediaTimescale: UInt32 = 1000
        let totalMs = UInt32((duration * 1000).rounded())
        let starts = chapters.map { UInt32((max($0.start, 0) * 1000).rounded()) }
        var deltas: [UInt32] = []
        for i in starts.indices {
            let end = i + 1 < starts.count ? starts[i + 1] : totalMs
            deltas.append(max(end > starts[i] ? end - starts[i] : 1, 1))
        }
        let mediaDuration = deltas.reduce(0, +)

        // Version 1 (64-bit) header once the duration no longer fits 32 bits
        // (≈27 h at a 44.1 kHz movie timescale) — UInt32(…) would trap.
        let movieDuration = UInt64(max(duration, 0) * Double(movieTimescale))
        var tkhd = Data()
        if movieDuration > UInt64(UInt32.max) {
            tkhd.appendBE32(0x0100_0002)                    // version 1, in movie, not enabled
            tkhd.appendBE64(0); tkhd.appendBE64(0)          // creation / modification
            tkhd.appendBE32(id)
            tkhd.appendBE32(0)
            tkhd.appendBE64(movieDuration)
        } else {
            tkhd.appendBE32(0x0000_0002)                    // version 0, in movie, not enabled
            tkhd.appendBE32(0); tkhd.appendBE32(0)          // creation / modification
            tkhd.appendBE32(id)
            tkhd.appendBE32(0)
            tkhd.appendBE32(UInt32(movieDuration))
        }
        tkhd.append(Data(count: 8))
        tkhd.appendBE16(0); tkhd.appendBE16(0)              // layer, alternate group
        tkhd.appendBE16(0); tkhd.appendBE16(0)              // volume, reserved
        for v: UInt32 in [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] { tkhd.appendBE32(v) }
        tkhd.appendBE32(0); tkhd.appendBE32(0)              // width, height

        var mdhd = Data()
        mdhd.appendBE32(0); mdhd.appendBE32(0); mdhd.appendBE32(0)
        mdhd.appendBE32(mediaTimescale)
        mdhd.appendBE32(mediaDuration)
        mdhd.appendBE16(0x55C4)                             // "und"
        mdhd.appendBE16(0)

        var hdlr = Data()
        hdlr.appendBE32(0); hdlr.appendBE32(0)
        hdlr.append(contentsOf: Array("text".utf8))
        hdlr.append(Data(count: 12))
        hdlr.append(contentsOf: Array("Chapters".utf8)); hdlr.append(0)

        var gmin = Data()
        gmin.appendBE32(0); gmin.appendBE16(0x0040)
        gmin.appendBE16(0x8000); gmin.appendBE16(0x8000); gmin.appendBE16(0x8000)
        gmin.appendBE16(0); gmin.appendBE16(0)
        var gtext = Data()
        for v: UInt32 in [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] { gtext.appendBE32(v) }

        var dref = Data()
        dref.appendBE32(0); dref.appendBE32(1)
        dref.appendBE32(12); dref.append(contentsOf: Array("url ".utf8)); dref.appendBE32(1)

        // 3GPP timed-text ('tx3g') sample entry — the MP4-native form that
        // CoreMedia accepts (its QuickTime 'text' parser rejects minimal
        // descriptions, which makes AVFoundation drop the whole track).
        var entry = Data()
        entry.append(Data(count: 6)); entry.appendBE16(1)  // reserved, data ref index
        entry.appendBE32(0)                                 // display flags
        entry.append(1); entry.append(0xFF)                 // horizontal / vertical justification
        entry.append(Data(count: 4))                        // background RGBA
        entry.append(Data(count: 8))                        // default text box
        entry.appendBE16(0); entry.appendBE16(0)            // style: start / end char
        entry.appendBE16(1); entry.append(0); entry.append(18)   // font id, face, size
        entry.append(contentsOf: [0xFF, 0xFF, 0xFF, 0xFF])  // text RGBA
        var ftab = Data()
        ftab.appendBE16(1); ftab.appendBE16(1)
        ftab.append(10); ftab.append(contentsOf: Array("Sans-Serif".utf8))
        entry.append(Atom("ftab", payload: ftab).serialized())
        var stsd = Data()
        stsd.appendBE32(0); stsd.appendBE32(1)
        stsd.append(Atom("tx3g", payload: entry).serialized())

        var stts = Data()
        stts.appendBE32(0); stts.appendBE32(UInt32(deltas.count))
        for d in deltas { stts.appendBE32(1); stts.appendBE32(d) }

        var stsz = Data()
        stsz.appendBE32(0); stsz.appendBE32(0); stsz.appendBE32(UInt32(sampleSizes.count))
        for s in sampleSizes { stsz.appendBE32(UInt32(s)) }

        var stsc = Data()
        stsc.appendBE32(0); stsc.appendBE32(1)
        stsc.appendBE32(1); stsc.appendBE32(UInt32(sampleSizes.count)); stsc.appendBE32(1)

        let wide = dataOffset > UInt64(UInt32.max)
        var stco = Data()
        stco.appendBE32(0); stco.appendBE32(1)
        if wide { stco.appendBE64(dataOffset) } else { stco.appendBE32(UInt32(dataOffset)) }

        let stbl = Atom("stbl", children: [
            Atom("stsd", payload: stsd), Atom("stts", payload: stts), Atom("stsc", payload: stsc),
            Atom("stsz", payload: stsz), Atom(wide ? "co64" : "stco", payload: stco)
        ])
        let minf = Atom("minf", children: [
            Atom("gmhd", payload: Atom("gmin", payload: gmin).serialized() + Atom("text", payload: gtext).serialized()),
            Atom("dinf", children: [Atom("dref", payload: dref)]),
            stbl
        ])
        let mdia = Atom("mdia", children: [Atom("mdhd", payload: mdhd), Atom("hdlr", payload: hdlr), minf])
        return Atom("trak", children: [Atom("tkhd", payload: tkhd), mdia])
    }

    static func trackID(of trak: Atom) -> UInt32? {
        guard let tkhd = trak.child("tkhd") else { return nil }
        let b = [UInt8](tkhd.payload)
        guard let version = b.first else { return nil }
        let id = be32(b, version == 1 ? 20 : 12)
        return id == 0 ? nil : id
    }

    static func handler(of trak: Atom) -> String? {
        guard let hdlr = trak.child("mdia")?.child("hdlr"), hdlr.payload.count >= 12 else { return nil }
        return String(bytes: [UInt8](hdlr.payload)[8..<12], encoding: .isoLatin1)
    }

    static func rewriteOffsets(_ payload: Data, wide: Bool, _ relocate: (UInt64) -> UInt64) -> Data {
        var b = [UInt8](payload)
        guard b.count >= 8 else { return payload }
        let count = Int(be32(b, 4))
        let step = wide ? 8 : 4
        for i in 0..<count {
            let at = 8 + i * step
            guard at + step <= b.count else { break }
            if wide { putBE64(&b, at, relocate(be64(b, at))) }
            else { putBE32(&b, at, UInt32(truncatingIfNeeded: relocate(UInt64(be32(b, at))))) }
        }
        return Data(b)
    }

    // MARK: Big-endian helpers

    static func be32(_ b: [UInt8], _ i: Int) -> UInt32 {
        guard i + 4 <= b.count else { return 0 }
        return UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }

    static func be64(_ b: [UInt8], _ i: Int) -> UInt64 {
        UInt64(be32(b, i)) << 32 | UInt64(be32(b, i + 4))
    }

    static func putBE32(_ b: inout [UInt8], _ i: Int, _ v: UInt32) {
        b[i] = UInt8(v >> 24); b[i + 1] = UInt8(v >> 16 & 0xFF); b[i + 2] = UInt8(v >> 8 & 0xFF); b[i + 3] = UInt8(v & 0xFF)
    }

    static func putBE64(_ b: inout [UInt8], _ i: Int, _ v: UInt64) {
        putBE32(&b, i, UInt32(v >> 32)); putBE32(&b, i + 4, UInt32(v & 0xFFFF_FFFF))
    }
}

extension Data {
    mutating func appendBE16(_ v: UInt16) { append(contentsOf: [UInt8(v >> 8), UInt8(v & 0xFF)]) }
    mutating func appendBE32(_ v: UInt32) {
        append(contentsOf: [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)])
    }
    mutating func appendBE64(_ v: UInt64) { appendBE32(UInt32(v >> 32)); appendBE32(UInt32(v & 0xFFFF_FFFF)) }
}
