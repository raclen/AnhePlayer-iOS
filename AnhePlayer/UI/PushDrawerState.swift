import SwiftUI

/// 与安卓推拉抽屉一致：连续进度、方向锁、速度优先及 42% 的距离阈值。
@MainActor final class PushDrawerState: ObservableObject {
    @Published private(set) var progress: CGFloat = 0
    @Published private(set) var targetOpen = false
    private var animation: Task<Void, Never>?
    private var dragOrigin: CGFloat?
    private var rejectedDrag = false
    private var lastTranslation: CGFloat = 0
    private var lastTime: Date?
    private var velocity: CGFloat = 0

    var visible: Bool { targetOpen || progress > 0.001 || dragOrigin != nil }

    func setOpen(_ open: Bool, reduceMotion: Bool, velocity: CGFloat = 0) {
        animation?.cancel()
        resetDrag()
        targetOpen = open
        let target: CGFloat = open ? 1 : 0
        guard !reduceMotion, abs(progress - target) > 0.001 else { progress = target; return }
        let start = progress, started = Date()
        // 临界阻尼弹簧不回弹；新拖动从实际逐帧进度接管，避免目标值与画面位置跳变。
        animation = Task { [weak self] in
            let omega: CGFloat = 20.5
            while !Task.isCancelled {
                guard let self else { return }
                let elapsed = CGFloat(Date().timeIntervalSince(started))
                let delta = start - target
                let value = target + (delta + (velocity + omega * delta) * elapsed) * CGFloat(exp(Double(-omega * elapsed)))
                self.progress = min(1, max(0, value))
                if elapsed >= 0.55 || (elapsed > 0.12 && abs(value - target) < 0.001) {
                    self.progress = target; self.animation = nil; return
                }
                do { try await Task.sleep(nanoseconds: 16_666_667) } catch { return }
            }
        }
    }

    func drag(_ value: DragGesture.Value, width: CGFloat, opening: Bool) {
        guard width > 0, !rejectedDrag else { return }
        if dragOrigin == nil {
            let x = value.translation.width, y = value.translation.height
            guard abs(x) > abs(y) * 1.15,
                  opening ? x > 0 : (progress < 0.999 || x < 0) else { rejectedDrag = true; return }
            animation?.cancel(); animation = nil
            dragOrigin = progress
            lastTranslation = 0; lastTime = value.time; velocity = 0
        }
        if let time = lastTime {
            let delta = value.time.timeIntervalSince(time)
            if delta > 0 { velocity = (value.translation.width - lastTranslation) / CGFloat(delta) }
        }
        lastTranslation = value.translation.width; lastTime = value.time
        progress = min(1, max(0, (dragOrigin ?? progress) + value.translation.width / width))
    }

    func endDrag(_ value: DragGesture.Value, width: CGFloat, reduceMotion: Bool) {
        guard dragOrigin != nil, !rejectedDrag, width > 0 else { resetDrag(); return }
        let sampled = lastTime.map { value.time.timeIntervalSince($0) <= 0.12 ? velocity : 0 } ?? 0
        // 单次回调的快速甩动也要响应；iOS 16 用系统预测距离补充速度采样。
        let predicted = (value.predictedEndTranslation.width - value.translation.width) / 0.25
        let speed = abs(sampled) >= 450 ? sampled : predicted
        let open = speed > 450 ? true : speed < -450 ? false : progress >= 0.42
        setOpen(open, reduceMotion: reduceMotion, velocity: min(6, max(-6, speed / width)))
    }

    private func resetDrag() {
        dragOrigin = nil; rejectedDrag = false; lastTime = nil; velocity = 0
    }

    func stop() {
        animation?.cancel(); animation = nil; resetDrag(); targetOpen = false; progress = 0
    }
}
