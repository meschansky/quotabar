import Foundation

/// The only side effect Spike Guard is allowed to have outside its own state:
/// putting one sentence of aggregate guidance on the clipboard.
///
/// It cannot copy a project, a session, or a path, because it accepts none of
/// them — only the provider that is spiking and the provider to continue in.
/// It also cannot stop, pause, launch, or send work to any CLI; QuotaBar never
/// touches a running tool.
@MainActor
final class SpikeGuardActionService {

    private let clipboard: any ClipboardWriting

    init(clipboard: any ClipboardWriting = PasteboardClipboard()) {
        self.clipboard = clipboard
    }

    /// Copies the switch guidance for one spike. The wording belongs to
    /// `SpikeGuardPresentation`, so the clipboard and the card cannot disagree.
    @discardableResult
    func copySwitchGuidance(from provider: ProviderID,
                            to alternative: RankedProvider) -> Bool {
        clipboard.replace(with: SpikeGuardPresentation.copyGuidance(
            from: provider, to: alternative.provider))
    }
}
