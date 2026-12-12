import Foundation

/// Rolling on-disk audio buffer (PRD D4, NFR-7, NFR-8).
///
/// Layout: `<root>/<session uuid>/<start sample, 12 digits>.pcm` chunk files holding
/// 16-bit little-endian mono PCM at 16 kHz, each at most `chunkSamples` long, plus a
/// `confirmed` marker file with the sample up to which text is saved. Every `append`
/// writes straight to the file, so killing the app loses nothing already appended.
/// State is rebuilt from the directory listing, so a new instance on the same root
/// (after a crash) sees what the previous process left behind.
///
/// Thread-safe: all state is guarded by one lock; file I/O happens under it, which is
/// fine for the small (≤ 1 s) writes and ≤ 15 s reads Mowa does.
public final class AudioBufferStore: @unchecked Sendable {
    public let rootDirectory: URL
    public let chunkSamples: Int

    private let prepareFile: @Sendable (URL) -> Void
    private let lock = NSLock()
    private var sessions: [UUID: SessionState] = [:]

    private struct Chunk {
        var start: Int64
        var count: Int64
        var url: URL
        var end: Int64 { start + count }
    }

    private final class SessionState {
        var directory: URL
        var chunks: [Chunk] = []
        var confirmed: Int64 = 0
        var recorded: Int64 = 0
        var writeHandle: FileHandle?
        var writeChunkIndex: Int?

        init(directory: URL) { self.directory = directory }

        deinit { try? writeHandle?.close() }
    }

    /// - Parameter prepareFile: called for every directory and file the store creates,
    ///   e.g. to set iOS file protection and exclude it from backups.
    public init(rootDirectory: URL, chunkSamples: Int = AudioSpec.sampleRate, prepareFile: @escaping @Sendable (URL) -> Void = { _ in }) {
        self.rootDirectory = rootDirectory
        self.chunkSamples = chunkSamples
        self.prepareFile = prepareFile
    }

    // MARK: - Public API

    /// Appends samples at the end of the session's audio and writes them to disk.
    public func append(sessionID: UUID, samples: [Float]) throws {
        guard !samples.isEmpty else { return }
        try withLock {
            guard let state = try state(for: sessionID, create: true) else { return }
            var offset = 0
            while offset < samples.count {
                let handle = try writableChunk(state)
                let idx = state.writeChunkIndex!
                let room = Int64(chunkSamples) - state.chunks[idx].count
                let n = min(Int(room), samples.count - offset)
                let data = Self.encode(samples[offset..<(offset + n)])
                try handle.write(contentsOf: data)
                state.chunks[idx].count += Int64(n)
                state.recorded += Int64(n)
                offset += n
            }
        }
    }

    /// Reads `[from, to)` as Float samples. Ranges no longer on disk read as silence;
    /// the range is clamped to what was recorded.
    public func read(sessionID: UUID, from: Int64, to: Int64) throws -> [Float] {
        try withLock {
            guard let state = try state(for: sessionID, create: false) else { return [] }
            let lower = max(0, from)
            let upper = min(to, state.recorded)
            guard upper > lower else { return [] }
            var out = [Float](repeating: 0, count: Int(upper - lower))
            for chunk in state.chunks where chunk.end > lower && chunk.start < upper {
                let s = max(lower, chunk.start)
                let e = min(upper, chunk.end)
                let handle = try FileHandle(forReadingFrom: chunk.url)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64((s - chunk.start) * 2))
                let data = try handle.read(upToCount: Int(e - s) * 2) ?? Data()
                Self.decode(data, into: &out, at: Int(s - lower))
            }
            return out
        }
    }

    /// Records that text is saved for all audio before `through`, then deletes the
    /// chunk files that lie entirely before it. The marker is written first, so a
    /// crash in between never makes recovery transcribe the same audio twice.
    public func markConfirmed(sessionID: UUID, through: Int64) throws {
        try withLock {
            guard let state = try state(for: sessionID, create: false) else { return }
            let newValue = min(max(state.confirmed, through), state.recorded)
            guard newValue > state.confirmed else { return }
            let marker = state.directory.appendingPathComponent("confirmed")
            let existed = FileManager.default.fileExists(atPath: marker.path)
            try Data(String(newValue).utf8).write(to: marker, options: .atomic)
            if !existed { prepareFile(marker) }
            state.confirmed = newValue

            var kept: [Chunk] = []
            var writeChunkStart: Int64?
            if let idx = state.writeChunkIndex { writeChunkStart = state.chunks[idx].start }
            for chunk in state.chunks {
                if chunk.end <= newValue {
                    if chunk.start == writeChunkStart {
                        try? state.writeHandle?.close()
                        state.writeHandle = nil
                        writeChunkStart = nil
                    }
                    try? FileManager.default.removeItem(at: chunk.url)
                } else {
                    kept.append(chunk)
                }
            }
            state.chunks = kept
            state.writeChunkIndex = writeChunkStart.flatMap { start in kept.firstIndex { $0.start == start } }
        }
    }

    public func confirmedThrough(sessionID: UUID) throws -> Int64 {
        try withLock { try state(for: sessionID, create: false)?.confirmed ?? 0 }
    }

    public func recordedSamples(sessionID: UUID) throws -> Int64 {
        try withLock { try state(for: sessionID, create: false)?.recorded ?? 0 }
    }

    /// Sessions that still have a folder on disk (left behind by a crash or a kill).
    public func pendingSessionIDs() throws -> [UUID] {
        try withLock {
            let fm = FileManager.default
            guard fm.fileExists(atPath: rootDirectory.path) else { return [] }
            let names = try fm.contentsOfDirectory(atPath: rootDirectory.path)
            return names.compactMap(UUID.init(uuidString:)).sorted { $0.uuidString < $1.uuidString }
        }
    }

    /// Deletes all of the session's audio.
    public func removeSession(_ sessionID: UUID) throws {
        try withLock {
            if let state = sessions.removeValue(forKey: sessionID) {
                try? state.writeHandle?.close()
                state.writeHandle = nil
            }
            let dir = sessionDirectory(sessionID)
            if FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.removeItem(at: dir)
            }
        }
    }

    // MARK: - Internals

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func sessionDirectory(_ id: UUID) -> URL {
        rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Loads (or creates) a session's state. Caller holds the lock.
    private func state(for id: UUID, create: Bool) throws -> SessionState? {
        if let s = sessions[id] { return s }
        let fm = FileManager.default
        let dir = sessionDirectory(id)
        if !fm.fileExists(atPath: dir.path) {
            guard create else { return nil }
            if !fm.fileExists(atPath: rootDirectory.path) {
                try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
                prepareFile(rootDirectory)
            }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            prepareFile(dir)
            let s = SessionState(directory: dir)
            sessions[id] = s
            return s
        }
        // Rebuild from disk.
        let s = SessionState(directory: dir)
        let marker = dir.appendingPathComponent("confirmed")
        if let data = fm.contents(atPath: marker.path),
           let text = String(data: data, encoding: .utf8),
           let value = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            s.confirmed = value
        }
        let names = try fm.contentsOfDirectory(atPath: dir.path)
        var chunks: [Chunk] = []
        for name in names where name.hasSuffix(".pcm") {
            guard let start = Int64(name.dropLast(4)) else { continue }
            let url = dir.appendingPathComponent(name)
            let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            chunks.append(Chunk(start: start, count: size / 2, url: url))
        }
        chunks.sort { $0.start < $1.start }
        s.chunks = chunks
        s.recorded = max(s.confirmed, chunks.last?.end ?? 0)
        sessions[id] = s
        return s
    }

    /// Returns the handle of a chunk with free room, creating a new chunk if needed.
    private func writableChunk(_ state: SessionState) throws -> FileHandle {
        if let handle = state.writeHandle, let idx = state.writeChunkIndex,
           state.chunks[idx].count < Int64(chunkSamples) {
            return handle
        }
        try? state.writeHandle?.close()
        state.writeHandle = nil
        let start = state.recorded
        let url = state.directory.appendingPathComponent(String(format: "%012lld", start) + ".pcm")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        prepareFile(url)
        let handle = try FileHandle(forWritingTo: url)
        state.chunks.append(Chunk(start: start, count: 0, url: url))
        state.writeChunkIndex = state.chunks.count - 1
        state.writeHandle = handle
        return handle
    }

    static func encode(_ samples: ArraySlice<Float>) -> Data {
        var bytes = [UInt8](repeating: 0, count: samples.count * 2)
        var i = 0
        for s in samples {
            let clamped = max(-1, min(1, s))
            let u = UInt16(bitPattern: Int16((clamped * 32767).rounded()))
            bytes[i] = UInt8(u & 0xFF)
            bytes[i + 1] = UInt8(u >> 8)
            i += 2
        }
        return Data(bytes)
    }

    static func decode(_ data: Data, into out: inout [Float], at offset: Int) {
        let bytes = [UInt8](data)
        let n = bytes.count / 2
        for i in 0..<n where offset + i < out.count {
            let u = UInt16(bytes[2 * i]) | (UInt16(bytes[2 * i + 1]) << 8)
            out[offset + i] = Float(Int16(bitPattern: u)) / 32767
        }
    }
}
