# 博杯 · AirPods 真掷版（iOS）

用 AirPods 里的运动传感器（`CMHeadphoneMotionManager`）真掷筊杯：把耳机扔出去，App 检测抛掷、落地，并判断落地时哪一面朝上。

- **平（阳面）** = 内侧出声网面朝上
- **凸（阴面）** = 外侧圆壳朝上
- 一平一凸 = 圣筊；两平 = 笑筊；两凸 = 阴筊

## 为什么一问分两掷

同一副 AirPods 同一时刻只有**主耳**会向外发送运动数据（iOS 的 `CoreMotion` 也只能拿到这一路），App 没法同时读出左右两只各自落地的朝向。所以流程是：

1. 先校准：把一只耳机平放，分别记录「平面朝上」和「凸面朝上」两种静止姿态下，加速度计读到的“向上”向量。
2. 第一掷：扔出去 → 落地静下来 → 用落定后的“向上”向量和两个校准向量比余弦，判断这次朝上的是平还是凸。
3. 第二掷：同一只耳机再扔一次，得到第二个结果。
4. 两个结果拼成圣筊 / 笑筊 / 阴筊。

## 构建

GitHub Actions 云端 macOS 构建（`.github/workflows/ios.yml`）：

- `xcodegen generate` 生成工程
- `xcodebuild archive` 产出未签名包
- 打包成 `Boobei-unsigned.ipa`，自动发布到 Release `v1.0`
- 构建日志推到 `ci-log` 分支

本地有 Mac 的话：

```bash
brew install xcodegen
xcodegen generate
open Boobei.xcodeproj   # 选自己的 Team 真机运行
```

## 安装到 iPhone（Windows）

1. 安装 Sideloadly 和 Apple Devices（或 iTunes）。
2. 用数据线连 iPhone，把 `Boobei-unsigned.ipa` 拖进 Sideloadly，填自己的 Apple ID 签名安装。
3. iOS 16+ 需先开「设置 → 隐私与安全性 → 开发者模式」并重启。
4. 免费 Apple ID 签的 App 7 天过期，到期重新签一次即可。

## 注意

- 真掷有风险：在床、沙发或地毯上方轻掷，别往硬地砸。
- 判断完全在本地完成，不联网、不收集数据。
