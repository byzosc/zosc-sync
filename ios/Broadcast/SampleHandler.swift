import os
import ReplayKit

/// iOS starts this when the person taps "Start Broadcast". It gets the screen and the sound of whatever app is running;
/// the pictures are dropped right here and only the sound goes to the computer.
final class SampleHandler: RPBroadcastSampleHandler {
    /// ReplayKit delivers on its own thread, and the end can come from any side at any moment
    private let box = OSAllocatedUnfairLock<SoundSender?>(uncheckedState: nil)
    private var stopSignal: Signal?
    private func take() -> SoundSender? { box.withLockUnchecked { s in defer { s = nil }; return s } }

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        SharedStore.adopt()
        guard let computer = SharedStore.computer else { return finish(SendStatus(phase: .failed, reason: .noComputer)) }
        let s = SoundSender(computer: computer, name: SharedStore.ownName) { [weak self] status in DispatchQueue.main.async { self?.finish(status) } }
        let group = BroadcastGroup.takeForStart(computer)
        box.withLockUnchecked { $0 = s }; s.start(replaying: group)
        stopSignal = Signal(SendStatus.stop) { [weak self] in self?.stopQuietly() }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with type: RPSampleBufferType) {
        if type == .audioApp { box.withLockUnchecked { $0 }?.take(sampleBuffer) }
    }

    /// The person stopped it from the red mark, or the screen locked: iOS ends every broadcast then, and says nothing about why
    override func broadcastFinished() {
        guard let s = take() else { return }; s.stop(remember: true)
        SendStatus(phase: .failed, reason: .ended).save()
    }

    /// iOS shows the text in an alert, whatever app the person is in
    private func finish(_ s: SendStatus) {
        _ = take(); if s.reason == .noComputer { s.save() }
        finishBroadcastWithError(NSError(domain: "OscSync", code: 1, userInfo: [NSLocalizedDescriptionKey: s.explanation]))
    }

    /// The Stop button in the app. Without an error there is no alert, but Swift does not let nil through, so it goes the Objective-C way.
    private func stopQuietly() {
        take()?.stop()
        perform(#selector(RPBroadcastSampleHandler.finishBroadcastWithError(_:)), with: nil)
    }
}
