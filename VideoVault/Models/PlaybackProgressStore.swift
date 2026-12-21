import Foundation
import Combine

/// 单个视频的播放进度记录。
struct PlaybackRecord: Codable, Equatable {
    var time: Double
    var duration: Double
    var updatedAt: Date
    /// 记录保存时的视频名与来源，用于「继续播放」在 ID 变化 / 同名视频存在时仍能找回正确的视频
    var videoName: String? = nil
    var sourceKey: String? = nil

    var fraction: Double {
        guard duration > 1 else { return 0 }
        return min(1, max(0, time / duration))
    }
}

/// 每个视频的播放进度（按稳定的视频 ID 持久化）。
/// 播放中约每 2 秒静默保存一次；离开播放页、切到后台、切换选集时立即保存。
final class PlaybackProgressStore: ObservableObject {
    static let shared = PlaybackProgressStore()

    @Published private(set) var records: [String: PlaybackRecord] = [:]

    private let storageKey = "vv.playbackProgress.v2"
    private let saveQueue = DispatchQueue(label: "com.coolio.xsplayer.progress", qos: .utility)
    private var pendingSave: DispatchWorkItem?

    private init() {
        load()
    }

    func record(for id: String) -> PlaybackRecord? { records[id] }

    func time(for id: String) -> Double { records[id]?.time ?? 0 }

    func fraction(for id: String) -> Double { records[id]?.fraction ?? 0 }

    /// 保存进度。已看到最后 2 秒内视为看完，自动清除记录（下次从头播放）。
    func update(id: String, time: Double, duration: Double, name: String? = nil, sourceKey: String? = nil) {
        guard time.isFinite, duration.isFinite else { return }
        let t = max(0, time)
        guard t >= 1 else { return }
        if duration > 0 {
            if duration - t <= 2.0 {
                if records[id] != nil {
                    records[id] = nil
                    schedulePersist()
                }
                return
            }
        }
        if let old = records[id], abs(old.time - t) < 0.4, abs(old.duration - duration) < 0.4 {
            // 位置没变也补全来源/名称（旧记录升级）
            if old.videoName == nil && name != nil || old.sourceKey == nil && sourceKey != nil {
                var updated = old
                updated.videoName = old.videoName ?? name
                updated.sourceKey = old.sourceKey ?? sourceKey
                records[id] = updated
                schedulePersist()
            }
            return
        }
        records[id] = PlaybackRecord(time: t, duration: duration, updatedAt: Date(),
                                     videoName: name, sourceKey: sourceKey)
        schedulePersist()
    }

    func remove(id: String) {
        if records.removeValue(forKey: id) != nil {
            schedulePersist()
        }
    }

    func clearAll() {
        guard !records.isEmpty else { return }
        records = [:]
        schedulePersist()
    }

    private func schedulePersist() {
        pendingSave?.cancel()
        let snapshot = records
        let key = storageKey
        let work = DispatchWorkItem {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            UserDefaults.standard.set(data, forKey: key)
        }
        pendingSave = work
        saveQueue.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: PlaybackRecord].self, from: data) else { return }
        records = decoded
    }
}

/// 剩余 / 进度时长展示（如 01:23:45）。
func formatClock(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "00:00" }
    let total = Int(seconds.rounded())
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
    return String(format: "%02d:%02d", m, s)
}
