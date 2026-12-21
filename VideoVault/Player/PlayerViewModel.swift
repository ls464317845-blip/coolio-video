import Foundation
import AVFoundation
import Combine
import SwiftUI

/// 播放器状态与逻辑，参考开源播放器（如 VLC / iina / KMPlayer）设计。
final class PlayerViewModel: ObservableObject {
    let player = AVPlayer()

    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var buffered: Double = 0
    @Published var speed: Double = 1.0
    @Published var isLocked = false
    @Published var showControls = true

    private var timeObserver: Any?
    private var cancellables = Set<AnyCancellable>()
    private var item: AVPlayerItem?
    private var endObserver: NSObjectProtocol?
    var loopEnabled = false

    init() {
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.loopEnabled else { return }
            self.player.seek(to: .zero)
            self.player.rate = Float(self.speed)
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    func load(url: URL) {
        let item = AVPlayerItem(url: url)
        self.item = item
        player.replaceCurrentItem(with: item)

        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard status == .readyToPlay else { return }
                let d = item.duration.seconds
                self?.duration = d.isFinite ? d : 0
            }
            .store(in: &cancellables)

        item.publisher(for: \.loadedTimeRanges)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ranges in
                guard let range = ranges.first?.timeRangeValue else { return }
                let end = CMTimeGetSeconds(CMTimeAdd(range.start, range.duration))
                self?.buffered = end.isFinite ? end : 0
            }
            .store(in: &cancellables)

        let interval = CMTime(value: 1, timescale: 10)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            self?.currentTime = CMTimeGetSeconds(time)
        }
    }

    func play() {
        player.rate = Float(speed)
        player.play()
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func togglePlay() {
        if isPlaying { pause() } else { play() }
    }

    func seek(to seconds: Double) {
        guard duration > 0 else { return }
        let clamped = min(max(0, seconds), duration)
        let time = CMTime(value: Int64(clamped * 1000), timescale: 1000)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(_ delta: Double) {
        seek(to: currentTime + delta)
    }

    func setSpeed(_ value: Double) {
        speed = value
        if isPlaying { player.rate = Float(value) }
    }

    func rewindToStart() {
        seek(to: 0)
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}
