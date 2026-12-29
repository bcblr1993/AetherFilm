import Foundation
import MediaPlayer

/// Bridges `FilmPlayer` state and user media-key / Control Center / Lock Screen commands
/// to `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`.
@MainActor final class NowPlayingCoordinator {
    struct Handlers {
        var play: @MainActor () -> Void
        var pause: @MainActor () -> Void
        var togglePlayPause: @MainActor () -> Void
        var skipForward: @MainActor (Double) -> Void
        var skipBackward: @MainActor (Double) -> Void
        var seek: @MainActor (Double) -> Void
        var nextTrack: @MainActor () -> Void
        var previousTrack: @MainActor () -> Void
    }

    private var targets: [(MPRemoteCommand, Any)] = []
    private let isActiveEnvironment: Bool

    init() {
        let env = ProcessInfo.processInfo.environment
        let args = ProcessInfo.processInfo.arguments
        let isAutomated = args.contains("--ui-testing") || env["XCTestConfigurationFilePath"] != nil
        self.isActiveEnvironment = !isAutomated
    }

    func activate(skipInterval: Double, hasNext: Bool, hasPrevious: Bool, handlers: Handlers) {
        guard isActiveEnvironment else { return }
        deactivate()
        let center = MPRemoteCommandCenter.shared()

        register(center.playCommand) { _ in
            Task { @MainActor in handlers.play() }
            return .success
        }
        register(center.pauseCommand) { _ in
            Task { @MainActor in handlers.pause() }
            return .success
        }
        register(center.togglePlayPauseCommand) { _ in
            Task { @MainActor in handlers.togglePlayPause() }
            return .success
        }

        let step = NSNumber(value: max(5, skipInterval))
        center.skipForwardCommand.preferredIntervals = [step]
        register(center.skipForwardCommand) { event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? skipInterval
            Task { @MainActor in handlers.skipForward(interval) }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [step]
        register(center.skipBackwardCommand) { event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? skipInterval
            Task { @MainActor in handlers.skipBackward(interval) }
            return .success
        }

        register(center.changePlaybackPositionCommand) { event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = positionEvent.positionTime
            Task { @MainActor in handlers.seek(target) }
            return .success
        }

        center.nextTrackCommand.isEnabled = hasNext
        if hasNext {
            register(center.nextTrackCommand) { _ in
                Task { @MainActor in handlers.nextTrack() }
                return .success
            }
        }
        center.previousTrackCommand.isEnabled = hasPrevious
        if hasPrevious {
            register(center.previousTrackCommand) { _ in
                Task { @MainActor in handlers.previousTrack() }
                return .success
            }
        }
    }

    func update(title: String, subtitle: String?, position: Double, duration: Double, rate: Float, isPlaying: Bool) {
        guard isActiveEnvironment else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position.isFinite ? max(0, position) : 0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate)
        ]
        if let subtitle, !subtitle.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = subtitle
        }
        if duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        #if os(macOS)
        center.playbackState = isPlaying ? .playing : .paused
        #endif
    }

    func deactivate() {
        guard isActiveEnvironment else { return }
        for (command, token) in targets {
            command.removeTarget(token)
            command.isEnabled = false
        }
        targets.removeAll()
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        #if os(macOS)
        center.playbackState = .stopped
        #endif
    }

    private func register(_ command: MPRemoteCommand, handler: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
        command.isEnabled = true
        let token = command.addTarget(handler: handler)
        targets.append((command, token))
    }
}
