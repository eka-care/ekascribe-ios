import Combine
import Foundation

protocol PipelineProtocol: AnyObject {
    func start() throws
    func startCoroutines()
    func pause()
    func resume() throws
    func stop() async -> FullAudioResult?
    func cancel()
    func resumeUploads(bid: String)

    var audioFocusFlow: AnyPublisher<Bool, Never> { get }
    var audioQualityFlow: AnyPublisher<AudioQualityMetrics, Never> { get }
    var voiceActivityFlow: AnyPublisher<VoiceActivityData, Never> { get }
}

protocol PipelineCreating {
    func create(
        sessionId: String,
        folderName: String,
        bid: String,
        deferUploads: Bool,
        onEvent: ((SessionEventName, EventType, String, [String: String]) -> Void)?
    ) -> PipelineProtocol
}
