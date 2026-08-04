import Foundation

/// Bounded regular-file tail reading for JSONL transcripts.
///
/// Never loads an entire transcript into memory. Reads at most
/// `maximumBytes` from the end of a regular file, discards a leading
/// partial record when the read started after byte zero, and discards
/// bytes after the final newline.
enum TranscriptTailReader {

    /// Complete newline-terminated lines from the tail of `url`.
    ///
    /// Returns an empty array for missing paths, directories, symlinks,
    /// unreadable files, or files with no complete line in the window.
    static func completeLines(at url: URL, maximumBytes: Int) -> [String] {
        guard maximumBytes > 0 else { return [] }

        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let fileSize = values.fileSize, fileSize > 0
        else { return [] }

        let readSize = min(fileSize, maximumBytes)
        let offset = fileSize - readSize
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }

        do {
            try handle.seek(toOffset: UInt64(offset))
            guard let data = try handle.read(upToCount: readSize), !data.isEmpty
            else { return [] }
            return lines(from: data, discardedLeadingPartial: offset > 0)
        } catch {
            return []
        }
    }

    /// Split retained tail bytes into complete lines.
    ///
    /// When the read did not start at byte zero, the first segment is a
    /// clipped leading record and is discarded. Bytes after the final
    /// newline are an incomplete final record and are discarded.
    static func lines(from data: Data, discardedLeadingPartial: Bool) -> [String] {
        guard let lastNewline = data.lastIndex(of: 0x0A) else { return [] }
        let complete = data[data.startIndex...lastNewline]
        var segments = complete.split(separator: 0x0A, omittingEmptySubsequences: false)
            .map { Data($0) }

        if discardedLeadingPartial, !segments.isEmpty {
            segments.removeFirst()
        }

        return segments.compactMap { segment in
            guard !segment.isEmpty else { return nil }
            // Lossy conversion replaces invalid UTF-8 rather than throwing.
            return String(decoding: segment, as: UTF8.self)
        }
    }
}
