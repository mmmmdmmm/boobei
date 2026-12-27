import Foundation
import Combine
import CoreMotion

/// 平 = 内侧出声网面朝上（阳面）；凸 = 外侧圆壳朝上（阴面）
enum Face: String {
    case flat = "平"
    case round = "凸"
}

struct Vec3: Codable {
    var x: Double
    var y: Double
    var z: Double
}

extension Vec3 {
    var length: Double { (x * x + y * y + z * z).squareRoot() }

    func normalized() -> Vec3 {
        let l = length
        guard l > 0.000001 else { return Vec3(x: 0, y: 0, z: 1) }
        return Vec3(x: x / l, y: y / l, z: z / l)
    }

    func dot(_ o: Vec3) -> Double { x * o.x + y * o.y + z * o.z }
}

/// 读取 AirPods 运动传感器（CMHeadphoneMotionManager），检测一次真实抛掷并判断落地时哪一面朝上。
///
/// 判断思路：
/// 1. 校准：耳机静置时总加速度（gravity + userAcceleration）的反方向即“向上”向量，平放记录一份、凸放记录一份。
/// 2. 掷出：轻微拿稳武装后，陀螺仪飙升、加速度飙升或出现失重（松手自由落体） → 进入飞行状态。
/// 3. 落地：飞行超过 0.20 秒后，角速度低且总加速度稳定在 1g 附近持续 0.35 秒 → 判定落定（避免受翻转后 CoreMotion gravity 滞后影响）。
/// 4. 朝向：取落定稳停期间的平均“向上”向量，和校准的两个向量比余弦相似度，谁大算哪面。
final class MotionEngine: NSObject, ObservableObject {

    enum Phase {
        case idle                 // 不监听掷出（未武装 / 已出结果）
        case calibrating(Face)
        case ready                // 已进入准备，拿稳后等待掷出
        case flying
        case landed
    }

    private let manager = CMHeadphoneMotionManager()
    private let defaults = UserDefaults.standard
    private let keyFlat = "boobei.calib.flat"
    private let keyRound = "boobei.calib.round"

    @Published private(set) var streaming = false
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var isArmed = false
    @Published private(set) var calibFlat: Vec3?
    @Published private(set) var calibRound: Vec3?
    @Published private(set) var liveRot = 0.0        // rad/s
    @Published private(set) var liveAcc = 0.0        // g (userAcceleration)
    @Published private(set) var liveTotalAcc = 1.0   // g (|gravity + userAcceleration|)
    @Published private(set) var liveDeltaAcc = 0.0   // g (帧间合加速度变化)
    @Published private(set) var liveSettle = 0.0     // s (稳停累计)
    @Published private(set) var dotFlat = 0.0
    @Published private(set) var dotRound = 0.0
    @Published private(set) var lastDotFlat: Double?
    @Published private(set) var lastDotRound: Double?
    @Published var note = ""

    /// 一次落地判定结束（nil 表示没看清）
    var onFace: ((Face?) -> Void)?
    /// 检测到掷出
    var onFlying: (() -> Void)?
    /// 飞行超时或断流
    var onTimeout: (() -> Void)?

    private var lastUpdate = Date.distantPast
    private var lastSeen = Date.distantPast
    private var lastTotalAcc: Vec3?
    private var restTime = 0.0
    private var freeFallTime = 0.0
    private var flyingStart = Date.distantPast
    private var settleTime = 0.0
    private var settleSumX = 0.0
    private var settleSumY = 0.0
    private var settleSumZ = 0.0
    private var settleCount = 0
    private var calibSumX = 0.0
    private var calibSumY = 0.0
    private var calibSumZ = 0.0
    private var calibCount = 0
    private var calibStart = Date()
    private var watchdog: Timer?

    override init() {
        super.init()
        calibFlat = load(keyFlat)
        calibRound = load(keyRound)
    }

    deinit {
        watchdog?.invalidate()
        manager.stopDeviceMotionUpdates()
    }

    var activeCalibration: Face? {
        if case .calibrating(let kind) = phase { return kind }
        return nil
    }

    var hasCalibration: Bool { calibFlat != nil && calibRound != nil }

    var phaseLabel: String {
        switch phase {
        case .idle: return "待命"
        case .calibrating(let f): return "校准\(f.rawValue)"
        case .ready: return isArmed ? "已武装（可掷）" : "等待拿稳"
        case .flying: return "飞行中（等落地）"
        case .landed: return "已落地"
        }
    }

    // MARK: - 持久化

    private func load(_ key: String) -> Vec3? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Vec3.self, from: data)
    }

    private func save(_ key: String, _ value: Vec3) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    // MARK: - 启停

    func start() {
        if manager.isDeviceMotionActive { return }
        guard manager.isDeviceMotionAvailable else {
            note = "此设备不支持读取耳机运动数据"
            return
        }
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            guard let self = self else { return }
            if let error = error {
                self.note = "运动数据出错：\(error.localizedDescription)"
                self.streaming = false
                return
            }
            guard let motion = motion else { return }
            self.handle(motion)
        }
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.tickWatchdog()
        }
    }

    private func tickWatchdog() {
        let now = Date()
        if activeCalibration == nil {
            let stale = now.timeIntervalSince(lastSeen) > 2.5
            if stale != !streaming {
                streaming = !stale
            }
        }

        if case .flying = phase {
            let elapsed = now.timeIntervalSince(flyingStart)
            let silence = now.timeIntervalSince(lastSeen)

            // 落地后耳机可能因离耳/静置暂停推送运动数据；若已采到稳定姿态且停流 >= 0.6s，直接落定
            if elapsed >= 0.20 && silence >= 0.60 && settleCount >= 1 {
                finishLanding(fallbackUp: nil)
                return
            }
            // 按真实经过时间判超时，或飞行中彻底断流 >= 2.5s，避免永远卡在「等落地」
            if elapsed >= 6.0 || (elapsed >= 0.30 && silence >= 2.5) {
                phase = .idle
                liveSettle = 0
                onTimeout?()
            }
        }
    }

    // MARK: - 校准

    func calibrate(_ kind: Face) {
        guard streaming else {
            note = "还没收到耳机数据：确认 AirPods 已连上 iPhone，拿起来晃一晃。"
            return
        }
        guard activeCalibration == nil else { return }
        note = ""
        calibSumX = 0
        calibSumY = 0
        calibSumZ = 0
        calibCount = 0
        calibStart = Date()
        phase = .calibrating(kind)

        // 超时保护
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            guard let self = self, self.activeCalibration == kind else { return }
            self.phase = .idle
            self.note = "校准超时：耳机得稳稳放着不动，再试一次。"
        }
    }

    func clearCalibration() {
        calibFlat = nil
        calibRound = nil
        defaults.removeObject(forKey: keyFlat)
        defaults.removeObject(forKey: keyRound)
        phase = .idle
        isArmed = false
        liveSettle = 0
        note = ""
    }

    // MARK: - 掷筊

    /// 武装：开始监听下一次抛掷
    func armThrow() {
        restTime = 0
        freeFallTime = 0
        flyingStart = Date.distantPast
        settleTime = 0
        settleSumX = 0
        settleSumY = 0
        settleSumZ = 0
        settleCount = 0
        liveSettle = 0
        isArmed = false
        phase = .ready
        note = ""
    }

    /// 回到不监听状态
    func disarm() {
        phase = .idle
        isArmed = false
        freeFallTime = 0
        settleTime = 0
        settleCount = 0
        liveSettle = 0
    }

    // MARK: - 传感器回调

    private func handle(_ motion: CMDeviceMotion) {
        let now = Date()
        let dt = min(max(now.timeIntervalSince(lastUpdate), 0.005), 0.12)
        lastUpdate = now
        lastSeen = now
        if !streaming { streaming = true }

        let g = motion.gravity
        let a = motion.userAcceleration
        let totalAcc = Vec3(x: g.x + a.x, y: g.y + a.y, z: g.z + a.z)
        let totalMag = totalAcc.length
        let deltaAcc: Double
        if let prev = lastTotalAcc {
            deltaAcc = Vec3(
                x: totalAcc.x - prev.x,
                y: totalAcc.y - prev.y,
                z: totalAcc.z - prev.z
            ).length
        } else {
            deltaAcc = 0
        }
        lastTotalAcc = totalAcc

        // 静止时总加速度就是真实重力，不受 AirPods 翻转后 CoreMotion gravity 估计滞后影响
        let up: Vec3
        if totalMag > 0.25 {
            up = Vec3(x: -totalAcc.x, y: -totalAcc.y, z: -totalAcc.z).normalized()
        } else {
            up = Vec3(x: -g.x, y: -g.y, z: -g.z).normalized()
        }

        let r = motion.rotationRate
        let rot = (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot()
        let acc = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
        liveRot = rot
        liveAcc = acc
        liveTotalAcc = totalMag
        liveDeltaAcc = deltaAcc
        if let cf = calibFlat { dotFlat = up.dot(cf) }
        if let cr = calibRound { dotRound = up.dot(cr) }

        switch phase {
        case .calibrating(let kind):
            calibSumX += up.x
            calibSumY += up.y
            calibSumZ += up.z
            calibCount += 1
            if now.timeIntervalSince(calibStart) >= 0.75 && calibCount >= 8 {
                let v = Vec3(x: calibSumX, y: calibSumY, z: calibSumZ).normalized()
                if kind == .flat {
                    calibFlat = v
                    save(keyFlat, v)
                } else {
                    calibRound = v
                    save(keyRound, v)
                }
                phase = .idle
                note = ""
            }

        case .ready:
            // 先轻微拿稳再允许触发，避免点按钮瞬间的手势误判成抛掷
            let magErr = abs(totalMag - 1.0)
            if rot < 1.2 && magErr < 0.22 {
                restTime += dt
            } else {
                restTime = 0
            }
            if restTime >= 0.20 && !isArmed {
                isArmed = true
            }

            // 失重检测：直接松手自由落体时 totalMag 会明显跌到 0.55g 以下
            if isArmed && totalMag < 0.55 {
                freeFallTime += dt
            } else {
                freeFallTime = 0
            }

            if isArmed && (rot > 3.0 || acc > 0.90 || freeFallTime >= 0.05) {
                isArmed = false
                freeFallTime = 0
                flyingStart = now
                settleTime = 0
                settleSumX = 0
                settleSumY = 0
                settleSumZ = 0
                settleCount = 0
                liveSettle = 0
                phase = .flying
                onFlying?()
            }

        case .flying:
            let elapsed = now.timeIntervalSince(flyingStart)
            let magErr = abs(totalMag - 1.0)
            // 用角速度 + 合加速度接近 1g 且帧间稳定判断落定，绕开翻转后 userAcceleration 长期偏大的问题
            let isStill = rot < 0.85 && magErr < 0.18 && deltaAcc < 0.12
            let isMoving = rot > 1.6 || magErr > 0.30 || deltaAcc > 0.25

            if isStill {
                settleTime += dt
                settleSumX += up.x
                settleSumY += up.y
                settleSumZ += up.z
                settleCount += 1
            } else if isMoving {
                settleTime = 0
                settleSumX = 0
                settleSumY = 0
                settleSumZ = 0
                settleCount = 0
            } else {
                // 轻微床面/桌面余震不直接清零，平滑回退
                settleTime = max(0, settleTime - dt * 0.5)
                if settleTime == 0 {
                    settleSumX = 0
                    settleSumY = 0
                    settleSumZ = 0
                    settleCount = 0
                }
            }
            liveSettle = settleTime

            if elapsed >= 0.20 && settleTime >= 0.35 && settleCount >= 4 {
                finishLanding(fallbackUp: up)
            } else if elapsed >= 6.0 {
                phase = .idle
                liveSettle = 0
                onTimeout?()
            }

        case .landed, .idle:
            break
        }
    }

    private func finishLanding(fallbackUp: Vec3?) {
        let settledUp: Vec3
        if settleCount > 0 {
            settledUp = Vec3(x: settleSumX, y: settleSumY, z: settleSumZ).normalized()
        } else if let fallbackUp = fallbackUp {
            settledUp = fallbackUp
        } else {
            phase = .idle
            liveSettle = 0
            onTimeout?()
            return
        }
        phase = .landed
        liveSettle = 0
        let face = classify(settledUp)
        onFace?(face)
    }

    /// 由落定后的“向上”向量判断朝上的是哪一面。
    ///
    /// 不再要求“像平放/凸放那样正对着”（AirPods 带柄，落地多半是歪着靠在柄上），
    /// 只比落在哪个半球：余弦更大的那面算朝上；两面几乎一样（正好侧立）才判没看清。
    private func classify(_ up: Vec3) -> Face? {
        guard let cf = calibFlat, let cr = calibRound else { return nil }
        let df = up.dot(cf)
        let dr = up.dot(cr)
        lastDotFlat = df
        lastDotRound = dr
        if abs(df - dr) < 0.12 { return nil }
        return df > dr ? .flat : .round
    }

    /// 两个校准方向是否接近相反（接近 180° 才算有效校准）
    var calibrationSeparation: Double? {
        guard let cf = calibFlat, let cr = calibRound else { return nil }
        return cf.dot(cr)
    }
}
