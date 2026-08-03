import Foundation

/// Converts bytes to an approximate token count.
///
/// No vendor ships a local tokenizer, and asking an API to count would spend
/// the very quota this app exists to protect. Four bytes per token is the
/// widely-used approximation for English prose and code; every figure derived
/// from it is presented with a `~`, the same way Gemini's inferred percentages
/// already are.
enum TokenEstimator {
    static let bytesPerToken = 4

    static func tokens(bytes: Int) -> Int {
        guard bytes > 0 else { return 0 }
        return (bytes + bytesPerToken - 1) / bytesPerToken
    }

    static func tokens(of text: String) -> Int {
        tokens(bytes: text.utf8.count)
    }
}
