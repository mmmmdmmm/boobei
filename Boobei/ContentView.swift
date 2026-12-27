import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}

private let gold = Color(hex: 0xE9B85C)
private let goldDim = Color(hex: 0xB98A3E)
private let ink = Color(hex: 0xF4E8D3)
private let soft = Color(hex: 0xC9B9A3)
private let muted = Color(hex: 0x9C8A74)

struct ContentView: View {
    @StateObject private var engine = MotionEngine()

    @State private var question = ""
    @State private var firstFace: Face?
    @State private var secondFace: Face?
    @State private var armed = false
    @State private var flying = false
    @State private var showCalib = false

    @State private var stampLabel = ""
    @State private var stampColor = gold
    @State private var verdictTitle = "心诚则灵"
    @State private var verdictColor = gold
    @State private var verdictText = "默念所问之事，轻掷耳机。"

    private var calibrated: Bool { engine.calibFlat != nil && engine.calibRound != nil }
    private var needCalib: Bool { !calibrated || showCalib }
    private var step: Int {
        if firstFace == nil { return 0 }
        if secondFace == nil { return 1 }
        return 2
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: 0x3D271B), Color(hex: 0x221811), Color(hex: 0x17120F), Color(hex: 0x0F0C0A)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 14) {
                    header
                    if !engine.streaming {
                        streamBanner
                    }
                    if needCalib {
                        calibrationPanel
                    } else {
                        stage
                        verdict
                        questionField
                        actionButton
                    }
                    footer
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { setup() }
    }

    // MARK: - 头部

    private var header: some View {
        VStack(spacing: 4) {
            Text("AIRPODS · 姿态数字孪生")
                .font(.system(size: 10, weight: .medium))
                .tracking(3.2)
                .foregroundColor(goldDim)
            Text("博杯")
                .font(.custom("Songti SC", size: 46))
                .fontWeight(.black)
                .tracking(6)
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color(hex: 0xFFE6AD), gold, Color(hex: 0xB47A2F)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
            Text("把耳机当筊杯，真掷，真听传感器")
                .font(.system(size: 12.5))
                .tracking(1.5)
                .foregroundColor(muted)
        }
        .padding(.top, 4)
    }

    private var streamBanner: some View {
        HStack(spacing: 8) {
            Circle().fill(Color(hex: 0xF0B35A)).frame(width: 7, height: 7)
            Text("还没收到耳机运动数据 · 连上 AirPods，拿起来晃一晃")
                .font(.system(size: 11.5))
                .foregroundColor(Color(hex: 0xE3C08A))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(hex: 0xF0B35A).opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: 999)
                .stroke(Color(hex: 0xF0B35A).opacity(0.30), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 999))
    }

    // MARK: - 校准面板

    private var calibrationPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("先校准两面")
                .font(.custom("Songti SC", size: 21))
                .fontWeight(.bold)
                .foregroundColor(gold)
            Text("拿一只耳机放在桌上，分别记录“内侧面朝上”和“外壳面朝上”两种静止姿态。以后每次落地，就看哪一面的方向对得上。校准一次就行。")
                .font(.system(size: 13))
                .lineSpacing(4)
                .foregroundColor(soft)

            calibRow(
                kind: .flat,
                title: "平（阳面）",
                desc: "内侧出声网面朝上，平放稳",
                done: engine.calibFlat != nil
            )
            calibRow(
                kind: .round,
                title: "凸（阴面）",
                desc: "外侧圆润外壳朝上，平放稳",
                done: engine.calibRound != nil
            )

            if !engine.note.isEmpty {
                Text(engine.note)
                    .font(.system(size: 12))
                    .foregroundColor(Color(hex: 0xF0B35A))
            }

            if let sep = engine.calibrationSeparation, sep > -0.4 {
                Text("两面校准方向太接近（余弦 \(String(format: "%.2f", sep))），落地可能判不准，建议按指定朝向重校。")
                    .font(.system(size: 11.5))
                    .foregroundColor(Color(hex: 0xF0B35A))
            }

            HStack(spacing: 10) {
                Text("转动 \(String(format: "%.1f", engine.liveRot)) rad/s")
                Text("加速度 \(String(format: "%.2f", engine.liveAcc)) g")
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(muted)

            if calibrated {
                Button {
                    showCalib = false
                    restart()
                } label: {
                    Text("校准完成，开始博杯")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 24)
                .fill(Color(hex: 0x241A14))
                .overlay(
                    RoundedRectangle(cornerRadius: 24)
                        .stroke(gold.opacity(0.18), lineWidth: 1)
                )
        )
    }

    private func calibRow(kind: Face, title: String, desc: String, done: Bool) -> some View {
        let active = engine.activeCalibration == kind
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.custom("Songti SC", size: 17))
                        .fontWeight(.bold)
                        .foregroundColor(ink)
                    if done {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 13))
                            .foregroundColor(Color(hex: 0x7FCB8A))
                    }
                }
                Text(desc)
                    .font(.system(size: 11.5))
                    .foregroundColor(muted)
            }
            Spacer()
            Button {
                engine.calibrate(kind)
            } label: {
                Text(active ? "采样中…" : (done ? "重校" : "校准"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(active ? muted : gold)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(gold.opacity(active ? 0.06 : 0.14))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(gold.opacity(active ? 0.15 : 0.45), lineWidth: 1)
                    )
            }
            .disabled(active)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(hex: 0x1C1410))
        )
    }

    // MARK: - 舞台

    private var stage: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 26)
                .fill(
                    RadialGradient(
                        colors: [Color(hex: 0xD8462B).opacity(0.20), .clear],
                        center: .center, startRadius: 20, endRadius: 220
                    )
                )
                .background(
                    LinearGradient(
                        colors: [Color(hex: 0x2A1F18), Color(hex: 0x1D1511), Color(hex: 0x16100D)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 26))
                .overlay(
                    RoundedRectangle(cornerRadius: 26)
                        .stroke(gold.opacity(0.18), lineWidth: 1)
                )

            VStack(spacing: 10) {
                // 印章
                ZStack {
                    if !stampLabel.isEmpty {
                        Text(stampLabel)
                            .font(.custom("Songti SC", size: 58))
                            .fontWeight(.black)
                            .tracking(4)
                            .foregroundColor(stampColor)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 16)
                                    .fill(Color(hex: 0x120C09).opacity(0.45))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 16)
                                    .stroke(stampColor, lineWidth: 3)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 11)
                                    .stroke(stampColor.opacity(0.55), lineWidth: 1)
                                    .padding(4)
                            )
                            .shadow(color: stampColor.opacity(0.30), radius: 18)
                            .rotationEffect(.degrees(-6))
                            .transition(.scale(scale: 2.2).combined(with: .opacity))
                    }
                }
                .frame(height: 96)

                // 两个筊位
                HStack(spacing: 18) {
                    slotCard(label: "第一掷", face: firstFace)
                    slotCard(label: "第二掷", face: secondFace)
                }
                .padding(.bottom, 14)

                // 状态提示
                if armed || flying {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(flying ? Color(hex: 0xFF8A68) : (engine.isArmed ? gold : goldDim))
                            .frame(width: 7, height: 7)
                            .opacity(flying ? 1 : 0.85)
                        Text(flying ? "掷出——等落地" : (engine.isArmed ? "监听中 · 可以掷了" : "先拿稳耳机…"))
                            .font(.system(size: 11.5))
                            .tracking(1.5)
                            .foregroundColor(flying ? Color(hex: 0xFF8A68) : (engine.isArmed ? gold : muted))
                    }
                    .padding(.bottom, 12)
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 292)
    }

    private func slotCard(label: String, face: Face?) -> some View {
        VStack(spacing: 6) {
            Text(label)
                .font(.system(size: 11))
                .tracking(2)
                .foregroundColor(muted)
            Text(face?.rawValue ?? "—")
                .font(.custom("Songti SC", size: 46))
                .fontWeight(.black)
                .foregroundColor(face == nil ? Color(hex: 0x5C4E40) : gold)
                .contentTransition(.opacity)
        }
        .frame(width: 122, height: 132)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(Color(hex: 0x120D0A).opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(face == nil ? gold.opacity(0.16) : gold.opacity(0.55), lineWidth: 1)
        )
    }

    // MARK: - 判词

    private var verdict: some View {
        VStack(spacing: 6) {
            Text(verdictTitle)
                .font(.custom("Songti SC", size: 19))
                .fontWeight(.bold)
                .tracking(2)
                .foregroundColor(verdictColor)
            Text(verdictText)
                .font(.system(size: 13))
                .lineSpacing(4)
                .multilineTextAlignment(.center)
                .foregroundColor(soft)
                .padding(.horizontal, 4)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 84, alignment: .top)
        .animation(.easeInOut(duration: 0.25), value: verdictTitle)
    }

    private var questionField: some View {
        TextField(
            "",
            text: $question,
            prompt: Text("所问何事？写下来或心里默念（可不填）").foregroundColor(Color(hex: 0x7D6D5B))
        )
        .font(.system(size: 13.5))
        .foregroundColor(ink)
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(hex: 0xFFF0D7).opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(gold.opacity(0.20), lineWidth: 1)
        )
        .autocorrectionDisabled()
        .submitLabel(.done)
        .disabled(step == 2)
    }

    // MARK: - 主按钮

    private var actionButton: some View {
        VStack(spacing: 8) {
            Button {
                primaryAction()
            } label: {
                VStack(spacing: 3) {
                    Text(primaryLabel)
                        .font(.custom("Songti SC", size: 23))
                        .fontWeight(.black)
                        .tracking(6)
                    Text(primarySubLabel)
                        .font(.system(size: 10))
                        .tracking(2.4)
                        .opacity(0.72)
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(armed || flying)
            .opacity((armed || flying) ? 0.72 : 1.0)

            if armed || flying {
                Button("取消本次") {
                    cancelThrow()
                }
                .font(.system(size: 12))
                .foregroundColor(muted)
                .padding(.top, 2)
            }
        }
    }

    private var primaryLabel: String {
        if step == 2 { return "再问一卦" }
        if flying { return "掷出——" }
        if armed {
            if !engine.isArmed { return "先拿稳耳机…" }
            return step == 0 ? "等待第一掷…" : "等待第二掷…"
        }
        return step == 0 ? "开始第一掷" : "准备第二掷"
    }

    private var primarySubLabel: String {
        if step == 2 { return "ASK AGAIN" }
        if flying { return "WAITING TO LAND" }
        if armed { return engine.isArmed ? "THROW THE AIRPOD" : "HOLD STEADY" }
        return step == 0 ? "TAP TO ARM · THROW ONE BUD" : "TAP TO ARM · THROW AGAIN"
    }

    private func primaryAction() {
        if step == 2 {
            restart()
            return
        }
        guard !armed, !flying else { return }
        engine.armThrow()
        armed = true
        flying = false
        verdictTitle = step == 0 ? "听候第一掷" : "听候第二掷"
        verdictColor = gold
        verdictText = "拿稳耳机，准备好了直接松手掷出。"
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func cancelThrow() {
        engine.disarm()
        armed = false
        flying = false
        verdictTitle = step == 0 ? "心诚则灵" : "第一掷 · \(firstFace?.rawValue ?? "")"
        verdictColor = step == 0 ? gold : Color(hex: 0xFF8A68)
        verdictText = step == 0 ? "默念所问之事，轻掷耳机。" : "已取消第二掷。准备好后重新点击准备第二掷。"
    }

    // MARK: - 底部

    private var footer: some View {
        VStack(spacing: 10) {
            if calibrated && !needCalib {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("运动数据：\(engine.streaming ? "已连接" : "等待中") · \(engine.phaseLabel)")
                        Text("转动速率 \(String(format: "%.2f", engine.liveRot)) rad/s")
                        Text("线加速度 \(String(format: "%.2f", engine.liveAcc)) g")
                        Text("合加速度 \(String(format: "%.2f", engine.liveTotalAcc)) g  变化 \(String(format: "%.2f", engine.liveDeltaAcc))")
                        Text("稳停计时 \(String(format: "%.2f", engine.liveSettle)) s")
                        Text("朝向余弦  平 \(String(format: "%.2f", engine.dotFlat))  凸 \(String(format: "%.2f", engine.dotRound))")
                        if let df = engine.lastDotFlat, let dr = engine.lastDotRound {
                            Text("上次落地  平 \(String(format: "%.2f", df))  凸 \(String(format: "%.2f", dr))")
                        }
                    }
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                } label: {
                    Text("传感器读数")
                        .font(.system(size: 11))
                        .foregroundColor(muted)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color(hex: 0xFFF0D7).opacity(0.035))
                )
            }

            Button("重新校准") {
                engine.disarm()
                engine.clearCalibration()
                armed = false
                flying = false
                showCalib = true
            }
            .font(.system(size: 11))
            .foregroundColor(goldDim)

            Text("真掷有风险：在床、沙发或地毯上方轻掷，别往硬地砸。\n同一副 AirPods 同一时刻只有主耳送运动数据，所以一问分两掷：同一只耳机掷两次，第一次算左筊，第二次算右筊。")
                .font(.system(size: 10.5))
                .lineSpacing(3)
                .multilineTextAlignment(.center)
                .foregroundColor(Color(hex: 0x6F6152))
        }
        .padding(.top, 4)
    }

    // MARK: - 逻辑

    private func setup() {
        UIApplication.shared.isIdleTimerDisabled = true

        engine.onFlying = {
            flying = true
            armed = false
            verdictTitle = "掷筊中…"
            verdictColor = gold
            verdictText = "耳机脱手，等它落地。"
        }

        engine.onFace = { face in
            handleLanding(face)
        }

        engine.onTimeout = {
            flying = false
            armed = false
            verdictTitle = "没等到落稳"
            verdictColor = gold
            verdictText = "可能落面还在晃动，或耳机停流了。捡起来再掷一次。"
        }

        engine.start()
    }

    private func handleLanding(_ face: Face?) {
        flying = false
        armed = false
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()

        guard let face = face else {
            verdictTitle = "没看清落点"
            verdictColor = gold
            var detail = ""
            if let df = engine.lastDotFlat, let dr = engine.lastDotRound {
                detail = "（平 \(String(format: "%.2f", df)) / 凸 \(String(format: "%.2f", dr))）"
            }
            verdictText = "耳机可能正好侧立着没落平\(detail)。捡起来，再掷一次。"
            return
        }

        if firstFace == nil {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                firstFace = face
            }
            verdictTitle = "第一掷 · \(face.rawValue)"
            verdictColor = Color(hex: 0xFF8A68)
            verdictText = "第一只筊落定。把耳机捡起来，再掷第二次。"
        } else {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                secondFace = face
            }
            finishReading()
        }
    }

    private func finishReading() {
        guard let a = firstFace, let b = secondFace else { return }

        let label: String
        let title: String
        let text: String
        let color: Color

        if a == .flat && b == .flat {
            label = "笑筊"
            title = "笑筊 · 笑而不答"
            text = "两平朝上。没表态——也许问题还不够清楚，也许你心里早有答案。把问题理一理，再问一次。"
            color = Color(hex: 0xF0B35A)
        } else if a == .round && b == .round {
            label = "阴筊"
            title = "阴筊 · 此路不通"
            text = "两凸朝上。不行，或者时机未到。换个问法，或者先放一放。"
            color = Color(hex: 0x9FB0BD)
        } else {
            label = "圣筊"
            title = "圣筊 · 神明应允"
            text = "一平一凸。方向对，放心去做。按习俗，大事要连掷三次圣筊才算确认。"
            color = Color(hex: 0xFF6A45)
        }

        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (q.isEmpty ? "" : "所问：\(q)\n") + text

        withAnimation(.spring(response: 0.38, dampingFraction: 0.62)) {
            stampLabel = label
            stampColor = color
        }
        verdictTitle = title
        verdictColor = color
        verdictText = body
        UINotificationFeedbackGenerator().notificationOccurred(a == .flat && b == .flat ? .warning : .success)
    }

    private func restart() {
        firstFace = nil
        secondFace = nil
        armed = false
        flying = false
        stampLabel = ""
        verdictTitle = "心诚则灵"
        verdictColor = gold
        verdictText = "默念所问之事，轻掷耳机。"
        engine.disarm()
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundColor(Color(hex: 0xFFF6E6))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                LinearGradient(
                    colors: [Color(hex: 0xE2583A), Color(hex: 0xC33C22), Color(hex: 0x9E2C17)],
                    startPoint: .top, endPoint: .bottom
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color(hex: 0xFFD896).opacity(0.55), lineWidth: 1.5)
            )
            .shadow(color: Color(hex: 0xC83A1E).opacity(0.35), radius: 14, x: 0, y: 8)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
