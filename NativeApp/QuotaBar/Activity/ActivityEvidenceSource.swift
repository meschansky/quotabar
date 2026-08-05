import Foundation
import Darwin

/// Safe, aggregate-only evidence produced from local provider activity.
///
/// This type intentionally has no raw text, paths, record identifiers, or session
/// identifiers. Raw JSONL bytes are consumed by a source's immediate parser and
/// must not outlive that scan.
struct ActivityEvidenceBatch: Equatable, Sendable {
    var segments: [ActivitySegmentEvidence] = []
    var filesOpened = 0
    var linesSkipped = 0
    var bytesRead = 0
    var succeeded = true
}

protocol ActivityEvidenceSource: Sendable {
    var provider: ProviderID { get }
    func scan(home: URL, since: Date) async -> ActivityEvidenceBatch
    func reset() async
}

/// Incrementally reads complete JSONL records from one regular file.
///
/// The actor retains only file identity and byte offset per standardized path.
/// It never retains decoded records or raw file bytes. If a file has more unread
/// bytes than the provided ceiling, it rejects that refresh without moving the
/// cursor so a later rotation/truncation or larger authorized read can recover.
actor IncrementalActivityJSONLReader {
    enum Outcome: Equatable, Sendable {
        case noData
        case read
        case exceededMaximumBytes
        case failure
    }

    /// Internal deterministic seam for verifying that I/O failures never leak
    /// record bytes or file locations through `ReadResult`.
    enum FailureInjection: Equatable, Sendable {
        case seek
        case read
    }

    struct ReadResult: Sendable {
        /// Complete newline-terminated JSONL records for immediate parsing only.
        let lines: [Data]
        /// Bytes read from disk during this call. A rejected over-ceiling file reads zero.
        let bytesRead: Int
        /// Whether this call opened the file.
        let opened: Bool
        /// `true` when unread data exceeded the caller's strict byte ceiling.
        let exceededMaximumBytes: Bool
        /// A content-free, path-free signal that the path now refers to a new
        /// file identity or a same-identity file that shrank below its cursor.
        let generationChanged: Bool
        /// A content-free, path-free status for adapter success accounting.
        let outcome: Outcome
    }

    private struct FileIdentity: Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
    }

    private struct Cursor: Sendable {
        let identity: FileIdentity
        let offset: UInt64
    }

    private var offsets: [String: Cursor] = [:]
    private let failureInjection: FailureInjection?

    init(failureInjection: FailureInjection? = nil) {
        self.failureInjection = failureInjection
    }

    func read(_ url: URL, maximumBytes: Int) -> ReadResult {
        guard maximumBytes > 0 else { return emptyResult() }

        let path = url.standardizedFileURL.path
        guard let metadata = lstatMetadata(at: path) else {
            if errno == ENOENT { offsets.removeValue(forKey: path) }
            return errno == ENOENT ? emptyResult() : failureResult()
        }
        guard metadata.isRegular else { return emptyResult() }

        let cursor = offsets[path]
        let preliminaryGenerationChanged = cursor.map {
            $0.identity != metadata.identity || metadata.size < $0.offset
        } ?? false
        let storedOffset = cursor?.identity == metadata.identity ? cursor!.offset : 0
        let preliminaryOffset = metadata.size < storedOffset ? 0 : storedOffset
        if metadata.size <= preliminaryOffset {
            offsets[path] = Cursor(identity: metadata.identity, offset: preliminaryOffset)
            return emptyResult(generationChanged: preliminaryGenerationChanged)
        }
        let preliminaryUnread = metadata.size - preliminaryOffset
        guard preliminaryUnread <= UInt64(maximumBytes) else {
            return ReadResult(lines: [], bytesRead: 0, opened: false,
                              exceededMaximumBytes: true,
                              generationChanged: preliminaryGenerationChanged,
                              outcome: .exceededMaximumBytes)
        }

        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return failureResult() }
        defer { _ = close(descriptor) }

        guard let opened = fstatMetadata(descriptor), opened.isRegular else {
            return failureResult()
        }

        let openedGenerationChanged = cursor.map {
            $0.identity != opened.identity || opened.size < $0.offset
        } ?? false
        let openedStoredOffset = cursor?.identity == opened.identity ? cursor!.offset : 0
        let normalizedOffset = opened.size < openedStoredOffset ? 0 : openedStoredOffset
        let unread = opened.size - normalizedOffset
        guard unread <= UInt64(maximumBytes) else {
            return ReadResult(lines: [], bytesRead: 0, opened: true,
                              exceededMaximumBytes: true,
                              generationChanged: openedGenerationChanged,
                              outcome: .exceededMaximumBytes)
        }

        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
            if failureInjection == .seek { throw InjectedFailure() }
            try handle.seek(toOffset: normalizedOffset)
            if failureInjection == .read { throw InjectedFailure() }
            let fresh = try handle.read(upToCount: Int(unread)) ?? Data()
            guard let newline = fresh.lastIndex(of: 0x0A) else {
                return ReadResult(lines: [], bytesRead: fresh.count, opened: true,
                                  exceededMaximumBytes: false,
                                  generationChanged: openedGenerationChanged,
                                  outcome: .read)
            }

            let complete = fresh[fresh.startIndex...newline]
            let lines = Array(complete)
                .split(separator: 0x0A, omittingEmptySubsequences: true)
                .map { Data($0) }
            offsets[path] = Cursor(identity: opened.identity,
                                   offset: normalizedOffset + UInt64(complete.count))
            return ReadResult(
                lines: lines,
                bytesRead: fresh.count,
                opened: true,
                exceededMaximumBytes: false,
                generationChanged: openedGenerationChanged,
                outcome: .read)
        } catch {
            return failureResult(opened: true)
        }
    }

    /// Places a *first-seen* file's cursor at the start of the last complete
    /// record within `maximumBytes` of its end, reading no content.
    ///
    /// Real transcripts are routinely several times the per-refresh ceiling, so
    /// without this an established install would reject every file forever and
    /// classify nothing. Skipping that backlog is also the correct answer:
    /// attributing quota to work done before the user opted in is out of scope.
    ///
    /// Deliberately limited to untracked paths. A file already being followed
    /// still fails closed when it outgrows the ceiling, so a burst mid-session
    /// is never silently skipped.
    @discardableResult
    func seedTailIfUntracked(_ url: URL, maximumBytes: Int) -> Bool {
        guard maximumBytes > 0 else { return false }
        let path = url.standardizedFileURL.path
        guard offsets[path] == nil else { return false }
        guard let metadata = lstatMetadata(at: path), metadata.isRegular else {
            return false
        }

        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return false }
        defer { _ = close(descriptor) }
        guard let opened = fstatMetadata(descriptor), opened.isRegular else {
            return false
        }
        guard opened.size > UInt64(maximumBytes) else {
            offsets[path] = Cursor(identity: opened.identity, offset: 0)
            return true
        }

        let start = opened.size - UInt64(maximumBytes)
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
            try handle.seek(toOffset: start)
            let probe = try handle.read(upToCount: Self.recordBoundaryProbeBytes)
                ?? Data()
            // Past the first newline, so a seeded cursor never begins mid-record.
            // With no newline in the probe the record is longer than the probe
            // window: skip it rather than parse a fragment of it.
            let skip = probe.firstIndex(of: 0x0A)
                .map { probe.distance(from: probe.startIndex, to: $0) + 1 }
                ?? probe.count
            offsets[path] = Cursor(identity: opened.identity,
                                   offset: start + UInt64(skip))
            return true
        } catch {
            return false
        }
    }

    /// One read to find a record boundary. Larger than any sane JSONL line and
    /// far smaller than the refresh ceiling.
    private static let recordBoundaryProbeBytes = 64 * 1_024

    func discardMissingFiles() {
        offsets = offsets.filter { FileManager.default.fileExists(atPath: $0.key) }
    }

    /// Keeps cursor state aligned with the source adapter's bounded candidate
    /// set. Evicted paths re-enter as fresh files and are read from byte zero.
    func retainOnly(_ urls: [URL]) {
        let retained = Set(urls.map { $0.standardizedFileURL.path })
        offsets = offsets.filter { retained.contains($0.key) }
    }

    /// Aggregate-only state seam for bounds tests. It exposes no path, record,
    /// offset, identity, or content value.
    func retainedCursorCount() -> Int {
        offsets.count
    }

    func reset() {
        offsets.removeAll(keepingCapacity: false)
    }

    private func emptyResult(generationChanged: Bool = false) -> ReadResult {
        ReadResult(lines: [], bytesRead: 0, opened: false, exceededMaximumBytes: false,
                   generationChanged: generationChanged, outcome: .noData)
    }

    private func failureResult(opened: Bool = false) -> ReadResult {
        ReadResult(lines: [], bytesRead: 0, opened: opened, exceededMaximumBytes: false,
                   generationChanged: false, outcome: .failure)
    }

    private func lstatMetadata(at path: String) -> FileMetadata? {
        var value = stat()
        guard lstat(path, &value) == 0 else { return nil }
        return FileMetadata(value)
    }

    private func fstatMetadata(_ descriptor: Int32) -> FileMetadata? {
        var value = stat()
        guard fstat(descriptor, &value) == 0 else { return nil }
        return FileMetadata(value)
    }

    private struct FileMetadata {
        let identity: FileIdentity
        let size: UInt64
        let isRegular: Bool

        init(_ value: stat) {
            identity = FileIdentity(device: UInt64(value.st_dev), inode: UInt64(value.st_ino))
            size = value.st_size > 0 ? UInt64(value.st_size) : 0
            isRegular = (value.st_mode & S_IFMT) == S_IFREG
        }
    }

    private struct InjectedFailure: Error {}
}
