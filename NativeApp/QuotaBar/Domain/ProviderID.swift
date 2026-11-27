import Foundation

/// The CLIs whose quota this app tracks.
///
/// Declaration order is the display order used everywhere in the UI.
/// Raw values are lower-case, but the Python implementation writes the
/// capitalised display name into `state.json` and `history.jsonl`, so decoding
/// accepts either spelling.
enum ProviderID: String, Codable, CaseIterable, Sendable {
    case claude, codex, grok, gemini, opendesign
    case kimi, kiro, qwen, copilot

    var displayName: String {
        switch self {
        case .opendesign: "OpenDesign"
        case .qwen: "Qwen Coding Plan"
        case .copilot: "GitHub Copilot"
        default: rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }

    /// How this provider's usage number was obtained. Inferred usage is never
    /// described as measured.
    var usageProvenance: String {
        switch self {
        case .claude, .codex, .opendesign: "measured"
        case .grok: "from logs"
        case .gemini: "estimated"
        case .kimi, .kiro, .qwen, .copilot: "unavailable"
        }
    }

    init?(caseInsensitive raw: String) {
        self.init(rawValue: raw.lowercased())
    }
}

extension ProviderID {
    init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let id = ProviderID(caseInsensitive: raw) else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "unknown provider \"\(raw)\""
            ))
        }
        self = id
    }
}

/// Lets dictionaries keyed by `ProviderID` decode from a JSON object rather
/// than the array-of-pairs form the standard library would otherwise use.
extension ProviderID: CodingKeyRepresentable {
    var codingKey: any CodingKey { AnyStringKey(rawValue) }

    init?<Key: CodingKey>(codingKey: Key) {
        self.init(caseInsensitive: codingKey.stringValue)
    }
}
