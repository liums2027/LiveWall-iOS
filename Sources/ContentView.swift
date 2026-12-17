import AVKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct PickedVideo: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("Picked_\(UUID().uuidString).\(received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension)")
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Self(url: dest)
        }
    }
}

struct ContentView: View {
    @State private var pickerItem: PhotosPickerItem?
    @State private var videoURL: URL?
    @State private var videoDuration: Double = 0
    @State private var player: AVPlayer?
    @State private var timeObserver: Any?

    // Edit parameters
    @State private var startSec: Double = 0
    @State private var durationSec: Double = 2.0
    @State private var coverOffsetSec: Double = 0
    @State private var aspectMode: AspectMode = .iphoneLock
    @State private var cropX: CGFloat = 0.5
    @State private var cropY: CGFloat = 0.5
    @State private var muteAudio: Bool = true
    @State private var showLockOverlay: Bool = true
    @State private var isPlaying: Bool = false

    // Export state
    @State private var isExporting: Bool = false
    @State private var exportProgress: Double = 0
    @State private var exportStatus: String = ""
    @State private var alertTitle: String = ""
    @State private var alertMessage: String = ""
    @State private var showAlert: Bool = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    previewStage
                    if videoURL != nil {
                        trimControlsCard
                        settingsCard
                        exportButton
                    } else {
                        welcomeTipCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
            }
            .background(Color(red: 0.05, green: 0.06, blue: 0.09).ignoresSafeArea())
            .navigationTitle("LiveWall 实况壁纸")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    PhotosPicker(selection: $pickerItem, matching: .videos) {
                        Label(videoURL == nil ? "选视频" : "换视频", systemImage: "film.stack")
                            .font(.subheadline.weight(.semibold))
                    }
                }
            }
            .onChange(of: pickerItem) { newItem in
                guard let newItem else { return }
                Task { await loadPickedVideo(newItem) }
            }
            .alert(alertTitle, isPresented: $showAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage)
            }
        }
    }

    // MARK: - Preview Stage

    private var previewStage: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .fill(Color.black)
                    .overlay(
                        RoundedRectangle(cornerRadius: 34, style: .continuous)
                            .stroke(Color.white.opacity(0.16), lineWidth: 3)
                    )

                if let player {
                    VideoPlayerLayerView(player: player, aspectMode: aspectMode, cropX: cropX, cropY: cropY)
                        .clipShape(RoundedRectangle(cornerRadius: 31, style: .continuous))
                        .padding(3)
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    guard aspectMode != .original else { return }
                                    cropX = min(1, max(0, cropX - value.translation.width / 800))
                                    cropY = min(1, max(0, cropY - value.translation.height / 1400))
                                }
                        )

                    if showLockOverlay {
                        lockScreenOverlay
                            .allowsHitTesting(false)
                    }
                } else {
                    PhotosPicker(selection: $pickerItem, matching: .videos) {
                        VStack(spacing: 12) {
                            Image(systemName: "sparkles.tv")
                                .font(.system(size: 44))
                                .foregroundStyle(.indigo)
                            Text("点击从相册选择视频")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text("纯本地原生合成 · 无水印 · 无压缩")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(24)
                    }
                }
            }
            .frame(width: 240, height: aspectMode == .vertical916 ? 426 : 520)
            .shadow(color: .black.opacity(0.6), radius: 24, y: 12)

            if videoURL != nil {
                HStack(spacing: 16) {
                    Button {
                        togglePlayback()
                    } label: {
                        Label(isPlaying ? "暂停预览" : "循环预览片段", systemImage: isPlaying ? "pause.fill" : "play.fill")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.1), in: Capsule())
                    }

                    Toggle("锁屏时钟预览", isOn: $showLockOverlay)
                        .labelsHidden()
                    Text("锁屏预览")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.top, 8)
    }

    private var lockScreenOverlay: some View {
        VStack {
            Capsule()
                .fill(Color.black)
                .frame(width: 72, height: 20)
                .padding(.top, 10)

            VStack(spacing: 2) {
                Text(formattedTodayDate)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                Text("09:41")
                    .font(.system(size: 50, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .shadow(color: .black.opacity(0.45), radius: 10)
            .padding(.top, 12)

            Spacer()

            HStack {
                Circle().fill(.black.opacity(0.35)).frame(width: 32, height: 32)
                    .overlay(Image(systemName: "flashlight.off.fill").font(.caption).foregroundStyle(.white))
                Spacer()
                Circle().fill(.black.opacity(0.35)).frame(width: 32, height: 32)
                    .overlay(Image(systemName: "camera.fill").font(.caption).foregroundStyle(.white))
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 12)

            Capsule()
                .fill(.white.opacity(0.85))
                .frame(width: 90, height: 4)
                .padding(.bottom, 10)
        }
    }

    // MARK: - Trim Controls

    private var trimControlsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("截取片段 & 封面帧")
                    .font(.headline)
                Spacer()
                Text(durationSec <= 2.5 ? "iOS 锁屏推荐时长" : "建议 ≤ 2.5s")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background((durationSec <= 2.5 ? Color.green : Color.orange).opacity(0.2), in: Capsule())
                    .foregroundStyle(durationSec <= 2.5 ? .green : .orange)
            }

            // Start time
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("起始位置").font(.subheadline)
                    Spacer()
                    Text(String(format: "%.2f s", startSec))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.indigo)
                }
                Slider(
                    value: $startSec,
                    in: 0...max(0.05, videoDuration - durationSec),
                    step: 0.05
                ) { _ in
                    seekPlayer(to: startSec)
                }
                .onChange(of: startSec) { newVal in
                    if !isPlaying { seekPlayer(to: newVal) }
                }
            }

            // Duration presets + slider
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("片段时长").font(.subheadline)
                    Spacer()
                    Text(String(format: "%.1f s", durationSec))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.indigo)
                }
                HStack(spacing: 8) {
                    ForEach([1.5, 2.0, 2.5, 3.0], id: \.self) { sec in
                        Button {
                            let clamped = min(max(0.8, videoDuration), sec)
                            durationSec = clamped
                            if startSec > max(0, videoDuration - durationSec) {
                                startSec = max(0, videoDuration - durationSec)
                            }
                            if coverOffsetSec > durationSec { coverOffsetSec = durationSec }
                        } label: {
                            Text(String(format: "%.1fs", sec))
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(
                                    abs(durationSec - sec) < 0.05 ? Color.indigo : Color.white.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 9)
                                )
                                .foregroundStyle(.white)
                        }
                    }
                }
            }

            // Cover frame offset
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("封面静图帧（息屏/静止画面）").font(.subheadline)
                    Spacer()
                    Text(String(format: "+%.2f s", coverOffsetSec))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.indigo)
                }
                Slider(value: $coverOffsetSec, in: 0...max(0.1, durationSec), step: 0.05)
                    .onChange(of: coverOffsetSec) { newVal in
                        isPlaying = false
                        player?.pause()
                        seekPlayer(to: startSec + newVal)
                    }
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - Settings

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("画面与输出设置").font(.headline)

            Picker("画面比例", selection: $aspectMode) {
                ForEach(AspectMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if aspectMode != .original {
                Text("提示：可直接在上方预览框内拖动画面微调裁切构图")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Toggle("去除音频（锁屏壁纸推荐静音）", isOn: $muteAudio)
                .font(.subheadline)
        }
        .padding(16)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - Export CTA

    private var exportButton: some View {
        VStack(spacing: 10) {
            Button {
                startExport()
            } label: {
                HStack {
                    if isExporting {
                        ProgressView().tint(.white)
                    }
                    Text(isExporting ? exportStatus : "✨ 一键保存为无水印实况壁纸")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(
                    LinearGradient(colors: [.indigo, .purple], startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 16)
                )
                .foregroundStyle(.white)
            }
            .disabled(isExporting)

            if isExporting {
                ProgressView(value: exportProgress)
                    .tint(.indigo)
            }
        }
    }

    private var welcomeTipCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("使用说明").font(.headline)
            Text("1. 点击上方选择任意相册视频。\n2. 截取 1.5 ~ 2.0 秒顺滑片段，拖动预览框调整锁屏构图。\n3. 点击保存后，直接去系统相册 → 分享 → 用作墙纸，点亮左下角实况图标即可。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineSpacing(4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - Helpers

    private var formattedTodayDate: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f.string(from: Date())
    }

    private func loadPickedVideo(_ item: PhotosPickerItem) async {
        do {
            guard let picked = try await item.loadTransferable(type: PickedVideo.self) else { return }
            let asset = AVURLAsset(url: picked.url)
            let dur = try await asset.load(.duration).seconds
            await MainActor.run {
                cleanupPlayer()
                videoURL = picked.url
                videoDuration = max(0.5, dur)
                startSec = 0
                durationSec = min(2.0, max(0.8, dur))
                coverOffsetSec = max(0, durationSec - 0.1)
                cropX = 0.5
                cropY = 0.5

                let newPlayer = AVPlayer(url: picked.url)
                newPlayer.isMuted = true
                player = newPlayer
                attachLoopObserver(to: newPlayer)
            }
        } catch {
            await MainActor.run {
                alertTitle = "读取视频失败"
                alertMessage = error.localizedDescription
                showAlert = true
            }
        }
    }

    private func attachLoopObserver(to p: AVPlayer) {
        let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
        timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            guard isPlaying else { return }
            let cur = time.seconds
            if cur >= startSec + durationSec || cur < startSec - 0.1 {
                p.seek(to: CMTime(seconds: startSec, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }

    private func cleanupPlayer() {
        if let obs = timeObserver, let p = player {
            p.removeTimeObserver(obs)
        }
        timeObserver = nil
        player?.pause()
        player = nil
        isPlaying = false
    }

    private func seekPlayer(to seconds: Double) {
        player?.seek(
            to: CMTime(seconds: max(0, seconds), preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    private func togglePlayback() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            seekPlayer(to: startSec)
            player.play()
            isPlaying = true
        }
    }

    private func startExport() {
        guard let url = videoURL else { return }
        player?.pause()
        isPlaying = false
        isExporting = true
        exportProgress = 0.05
        exportStatus = "准备中..."

        let opts = LivePhotoOptions(
            startSeconds: startSec,
            durationSeconds: durationSec,
            coverOffsetSeconds: coverOffsetSec,
            aspectMode: aspectMode,
            cropXRatio: cropX,
            cropYRatio: cropY,
            muteAudio: muteAudio
        )

        Task {
            do {
                try await LivePhotoGenerator.generateAndSave(sourceURL: url, options: opts) { p, msg in
                    Task { @MainActor in
                        exportProgress = p
                        exportStatus = msg
                    }
                }
                await MainActor.run {
                    isExporting = false
                    alertTitle = "🎉 已保存到相册"
                    alertMessage = "无水印实况照片已写入「最近项目」，现在去系统相册打开它 → 点左下角分享 →「用作墙纸」即可！"
                    showAlert = true
                }
            } catch {
                await MainActor.run {
                    isExporting = false
                    alertTitle = "生成失败"
                    alertMessage = error.localizedDescription
                    showAlert = true
                }
            }
        }
    }
}

// MARK: - Custom AVPlayerLayer wrapper supporting aspect fill + crop pan preview

struct VideoPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let aspectMode: AspectMode
    let cropX: CGFloat
    let cropY: CGFloat

    func makeUIView(context: Context) -> PlayerContainerView {
        let v = PlayerContainerView()
        v.playerLayer.player = player
        return v
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        uiView.playerLayer.player = player
        uiView.playerLayer.videoGravity = (aspectMode == .original) ? .resizeAspect : .resizeAspectFill
        uiView.setCropOffset(xRatio: cropX, yRatio: cropY, enabled: aspectMode != .original)
    }

    final class PlayerContainerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

        func setCropOffset(xRatio: CGFloat, yRatio: CGFloat, enabled: Bool) {
            guard enabled else {
                playerLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                return
            }
            // Subtle visual pan feedback inside preview box
            let dx = (0.5 - xRatio) * 0.25
            let dy = (0.5 - yRatio) * 0.25
            playerLayer.contentsRect = CGRect(x: dx, y: dy, width: 1, height: 1)
        }
    }
}
