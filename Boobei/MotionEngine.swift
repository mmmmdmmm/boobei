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
/// 1. 校准：耳机静置时加速度计读到的“向上”方向在耳机坐标系里的向量，平放记录一份、凸放记录一份。
/// 2. 掷出：静置武装后，陀螺仪角速度或加速度突然飙升 → 进入飞行状态。
/// 3. 落地：飞行超过 0.25 秒后，角速度和线加速度同时安静下来并持续 0.5 秒 → 判定落定。
/// 4. 朝向：取落定后的“向上”向量，和校准的两个向量比余弦相似度，谁大算哪面。
final class MotionEngine: NSObject, ObservableObject {

    enum Phase {
        case idle                 // 不监听掷出（未武装 / 已出结果）
        case calibrating(Face)
        case ready                // 已武装，等待掷出
        case flying
        case landed
    }

    private let manager = CMHeadphoneMotionManager()
    private let defaults = UserDefaults.standard
    private let keyFlat = "boobei.calib.flat"
    private let keyRound = "boobei.calib.round"

    @Published private(set) var streaming = false
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var calibFlat: Vec3?
    @Published private(set) var calibRound: Vec3?
    @Published private(set) var liveRot = 0.0        // rad/s
    @Published private(set) var liveAcc = 0.0        // g
    @Published private(set) var dotFlat = 0.0
    @Published private(set) var dotRound = 0.0
    @Published private(set) var lastDotFlat: Double?
    @Published private(set) var lastDotRound: Double?
    @Published var note = ""

    /// 一次落地判定结束（nil 表示没看清）
    var onFace: ((Face?) -> Void)?
    /// 检测到掷出
    var onFlying: (() -> Void)?
    /// 飞行超时
    var onTimeout: (() -> Void)?

    private var lastUpdate = Date.distantPast
    private var lastSeen = Date.distantPast
    private var restTime = 0.0
    private var armed = false
    private var flyingTime = 0.0
    private var settleTime = 0.0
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
        watchdog = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            guard self.activeCalibration == nil else { return }
            let stale = Date().timeIntervalSince(self.lastSeen) > 2.5
            if stale != !self.streaming {
                self.streaming = !stale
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
        note = ""
    }

    // MARK: - 掷筊

    /// 武装：开始监听下一次抛掷
    func armThrow() {
        restTime = 0
        flyingTime = 0
        settleTime = 0
        armed = false
        phase = .ready
        note = ""
    }

    /// 回到不监听状态
    func disarm() {
        phase = .idle
        armed = false
    }

    // MARK: - 传感器回调

    private func handle(_ motion: CMDeviceMotion) {
        let now = Date()
        let dt = min(max(now.timeIntervalSince(lastUpdate), 0.005), 0.12)
        lastUpdate = now
        lastSeen = now
        if !streaming { streaming = true }

        let g = motion.gravity
        let up = Vec3(x: -g.x, y: -g.y, z: -g.z).normalized()

        let r = motion.rotationRate
        let rot = (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot()
        let a = motion.userAcceleration
        let acc = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
        liveRot = rot
        liveAcc = acc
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
            // 先静置一会儿再允许触发，避免拿耳机的手势误判成抛掷
            if rot < 0.8 && acc < 0.10 {
                restTime += dt
            } else {
                restTime = 0
            }
            if restTime >= 0.30 { armed = true }
            if armed && (rot > 4.0 || acc > 1.2) {
                armed = false
                flyingTime = 0
                settleTime = 0
                phase = .flying
                onFlying?()
            }

        case .flying:
            flyingTime += dt
            if rot < 0.7 && acc < 0.12 {
                settleTime += dt
            } else {
                settleTime = 0
            }
            if flyingTime >= 0.25 && settleTime >= 0.50 {
                phase = .landed
                let face = classify(up)
                onFace?(face)
            } else if flyingTime > 8.0 {
                phase = .idle
                onTimeout?()
            }

        case .landed, .idle:
            break
        }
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
