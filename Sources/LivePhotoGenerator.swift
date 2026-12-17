import AVFoundation
import CoreMedia
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

enum AspectMode: String, CaseIterable, Identifiable {
    case iphoneLock = "iPhone 锁屏 (9:19.5)"
    case vertical916 = "标准竖屏 (9:16)"
    case original = "保持原比例"

    var id: String { rawValue }

    var targetRatio: CGFloat? {
        switch self {
        case .iphoneLock: return 9.0 / 19.5
        case .vertical916: return 9.0 / 16.0
        case .original: return nil
        }
    }
}

struct LivePhotoOptions {
    var startSeconds: Double
    var durationSeconds: Double
    var coverOffsetSeconds: Double
    var aspectMode: AspectMode
    var cropXRatio: CGFloat // 0.0 ... 1.0
    var cropYRatio: CGFloat // 0.0 ... 1.0
    var muteAudio: Bool
    var targetFPS: Int32 = 60
}

enum LivePhotoError: LocalizedError {
    case noVideoTrack
    case photoPermissionDenied
    case writerSetupFailed(String)
    case imageExtractionFailed
    case imageWriteFailed
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "无法读取该视频的画面轨道。"
        case .photoPermissionDenied: return "没有相册写入权限，请在「设置 → 隐私 → 照片」中允许访问。"
        case .writerSetupFailed(let msg): return "视频编码器初始化失败：\(msg)"
        case .imageExtractionFailed: return "无法提取封面静图帧。"
        case .imageWriteFailed: return "写入实况封面图失败。"
        case .saveFailed(let msg): return "保存到相册失败：\(msg)"
        }
    }
}

final class LivePhotoGenerator {

    static func generateAndSave(
        sourceURL: URL,
        options: LivePhotoOptions,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        // 1. Check Photos permission first
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw LivePhotoError.photoPermissionDenied
        }

        let assetIdentifier = UUID().uuidString
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveWall_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let movURL = tempDir.appendingPathComponent("IMG_LIVE.MOV")
        let useHEIC = (CGImageDestinationCopyTypeIdentifiers() as? [String])?.contains(UTType.heic.identifier) ?? false
        let imgURL = tempDir.appendingPathComponent(useHEIC ? "IMG_LIVE.HEIC" : "IMG_LIVE.JPG")

        progress(0.10, "正在分析视频与构图...")
        try await exportPairedMOV(
            sourceURL: sourceURL,
            outputURL: movURL,
            assetIdentifier: assetIdentifier,
            options: options,
            progress: progress
        )

        progress(0.75, "正在提取高清封面帧...")
        try await exportPairedImage(
            fromMOV: movURL,
            outputURL: imgURL,
            useHEIC: useHEIC,
            assetIdentifier: assetIdentifier,
            coverOffsetSeconds: options.coverOffsetSeconds
        )

        progress(0.90, "正在写入 iPhone 系统相册...")
        try await saveToPhotoLibrary(photoURL: imgURL, videoURL: movURL)
        progress(1.0, "完成！")
    }

    // MARK: - 1. Native AVAssetWriter Paired MOV + still-image-time Metadata Track

    private static func exportPairedMOV(
        sourceURL: URL,
        outputURL: URL,
        assetIdentifier: String,
        options: LivePhotoOptions,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        let asset = AVURLAsset(url: sourceURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let srcVideoTrack = videoTracks.first else {
            throw LivePhotoError.noVideoTrack
        }

        let naturalSize = try await srcVideoTrack.load(.naturalSize)
        let preferredTransform = try await srcVideoTrack.load(.preferredTransform)
        let transformedRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let displayWidth = abs(transformedRect.width)
        let displayHeight = abs(transformedRect.height)

        let totalDuration = try await asset.load(.duration).seconds
        let safeStart = max(0, min(totalDuration - 0.5, options.startSeconds))
        let safeDur = max(0.5, min(totalDuration - safeStart, options.durationSeconds))
        let timeRange = CMTimeRange(
            start: CMTime(seconds: safeStart, preferredTimescale: 600),
            duration: CMTime(seconds: safeDur, preferredTimescale: 600)
        )

        // Compute crop & output render size (even dimensions)
        let (renderSize, cropTransform) = computeCropTransform(
            naturalSize: naturalSize,
            preferredTransform: preferredTransform,
            displayWidth: displayWidth,
            displayHeight: displayHeight,
            aspectMode: options.aspectMode,
            cropXRatio: options.cropXRatio,
            cropYRatio: options.cropYRatio
        )

        // Build composition for exact trim + crop + rotation
        let composition = AVMutableComposition()
        guard let compVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw LivePhotoError.writerSetupFailed("无法创建视频组合轨道")
        }
        try compVideoTrack.insertTimeRange(timeRange, of: srcVideoTrack, at: .zero)

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: options.targetFPS)

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: timeRange.duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compVideoTrack)
        layerInstruction.setTransform(cropTransform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        videoComposition.instructions = [instruction]

        // Optional audio track
        var hasAudio = false
        if !options.muteAudio {
            let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            if let srcAudioTrack = audioTracks.first,
               let compAudioTrack = composition.addMutableTrack(
                   withMediaType: .audio,
                   preferredTrackID: kCMPersistentTrackID_Invalid
               ) {
                try? compAudioTrack.insertTimeRange(timeRange, of: srcAudioTrack, at: .zero)
                hasAudio = true
            }
        }

        // Setup AVAssetReader
        let reader = try AVAssetReader(asset: composition)
        let videoReaderOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: [compVideoTrack],
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        videoReaderOutput.videoComposition = videoComposition
        videoReaderOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoReaderOutput) else {
            throw LivePhotoError.writerSetupFailed("无法添加视频读取器")
        }
        reader.add(videoReaderOutput)

        var audioReaderOutput: AVAssetReaderAudioMixOutput?
        if hasAudio {
            let compAudioTracks = composition.tracks(withMediaType: .audio)
            let aOut = AVAssetReaderAudioMixOutput(
                audioTracks: compAudioTracks,
                audioSettings: [AVFormatIDKey: kAudioFormatLinearPCM]
            )
            aOut.alwaysCopiesSampleData = false
            if reader.canAdd(aOut) {
                reader.add(aOut)
                audioReaderOutput = aOut
            }
        }

        // Setup AVAssetWriter (.mov) with Apple Content Identifier
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        let contentIdItem = AVMutableMetadataItem()
        contentIdItem.key = "com.apple.quicktime.content.identifier" as NSString
        contentIdItem.keySpace = .quickTimeMetadata
        contentIdItem.value = assetIdentifier as NSString
        contentIdItem.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [contentIdItem]

        // Video Writer Input: Native HEVC (H.265) 60fps for iOS 17+ Lock Screen Settling Effect
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(renderSize.width),
            AVVideoHeightKey: Int(renderSize.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 12_000_000,
                AVVideoExpectedSourceFrameRateKey: Int(options.targetFPS),
            ],
        ]
        let videoWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoWriterInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoWriterInput) else {
            throw LivePhotoError.writerSetupFailed("无法添加视频写入器")
        }
        writer.add(videoWriterInput)

        // Audio Writer Input (optional AAC)
        var audioWriterInput: AVAssetWriterInput?
        if audioReaderOutput != nil {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 44100,
                AVEncoderBitRateKey: 128_000,
            ]
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aIn.expectsMediaDataInRealTime = false
            if writer.canAdd(aIn) {
                writer.add(aIn)
                audioWriterInput = aIn
            }
        }

        // Apple Official Timed Metadata Track: com.apple.quicktime.still-image-time
        let spec: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String:
                "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String:
                kCMMetadataBaseDataType_SInt8 as String,
        ]
        var metaFormatDesc: CMFormatDescription?
        let fmtStatus = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [spec] as CFArray,
            formatDescriptionOut: &metaFormatDesc
        )
        guard fmtStatus == noErr, let desc = metaFormatDesc else {
            throw LivePhotoError.writerSetupFailed("无法创建 still-image-time 元数据格式")
        }
        let metadataInput = AVAssetWriterInput(
            mediaType: .metadata,
            outputSettings: nil,
            sourceFormatHint: desc
        )
        let metadataAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metadataInput)
        guard writer.canAdd(metadataInput) else {
            throw LivePhotoError.writerSetupFailed("无法添加实况元数据轨道")
        }
        writer.add(metadataInput)

        // Start reading & writing
        guard reader.startReading() else {
            throw LivePhotoError.writerSetupFailed(reader.error?.localizedDescription ?? "读取启动失败")
        }
        guard writer.startWriting() else {
            throw LivePhotoError.writerSetupFailed(writer.error?.localizedDescription ?? "写入启动失败")
        }
        writer.startSession(atSourceTime: .zero)

        // Write still-image-time metadata sample at coverOffsetSeconds
        let stillSec = max(0.0, min(safeDur - 0.05, options.coverOffsetSeconds))
        let stillItem = AVMutableMetadataItem()
        stillItem.key = "com.apple.quicktime.still-image-time" as NSString
        stillItem.keySpace = .quickTimeMetadata
        stillItem.value = 0 as NSNumber
        stillItem.dataType = kCMMetadataBaseDataType_SInt8 as String
        let stillTimeRange = CMTimeRange(
            start: CMTime(seconds: stillSec, preferredTimescale: 600),
            duration: CMTime(value: 20, timescale: 600)
        )
        metadataAdaptor.append(AVTimedMetadataGroup(items: [stillItem], timeRange: stillTimeRange))
        metadataInput.markAsFinished()

        // Pump video & audio buffers concurrently with unbalanced-leave guards
        let totalSecs = max(0.1, safeDur)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()

            group.enter()
            let videoQueue = DispatchQueue(label: "livewall.video.encode")
            var videoFinished = false
            videoWriterInput.requestMediaDataWhenReady(on: videoQueue) {
                if videoFinished { return }
                while videoWriterInput.isReadyForMoreMediaData {
                    if writer.status != .writing {
                        videoFinished = true
                        videoWriterInput.markAsFinished()
                        group.leave()
                        return
                    }
                    if let sample = videoReaderOutput.copyNextSampleBuffer() {
                        let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                        let ratio = min(1.0, max(0.0, pts / totalSecs))
                        progress(0.15 + ratio * 0.55, "正在编码实况视频 \(Int(ratio * 100))%...")
                        videoWriterInput.append(sample)
                    } else {
                        videoFinished = true
                        videoWriterInput.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }

            if let aOut = audioReaderOutput, let aIn = audioWriterInput {
                group.enter()
                let audioQueue = DispatchQueue(label: "livewall.audio.encode")
                var audioFinished = false
                aIn.requestMediaDataWhenReady(on: audioQueue) {
                    if audioFinished { return }
                    while aIn.isReadyForMoreMediaData {
                        if writer.status != .writing {
                            audioFinished = true
                            aIn.markAsFinished()
                            group.leave()
                            return
                        }
                        if let sample = aOut.copyNextSampleBuffer() {
                            aIn.append(sample)
                        } else {
                            audioFinished = true
                            aIn.markAsFinished()
                            group.leave()
                            return
                        }
                    }
                }
            }

            group.notify(queue: .global(qos: .userInitiated)) {
                continuation.resume()
            }
        }

        await writer.finishWriting()
        if writer.status != .completed {
            throw LivePhotoError.writerSetupFailed(writer.error?.localizedDescription ?? "编码未完成")
        }
    }

    // MARK: - 2. Extract Cover Frame (HEIC/JPEG) + Inject Apple MakerNote Key "17"

    private static func exportPairedImage(
        fromMOV movURL: URL,
        outputURL: URL,
        useHEIC: Bool,
        assetIdentifier: String,
        coverOffsetSeconds: Double
    ) async throws {
        let asset = AVURLAsset(url: movURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let targetTime = CMTime(seconds: max(0, coverOffsetSeconds), preferredTimescale: 600)
        let cgImage: CGImage
        do {
            let result = try await generator.image(at: targetTime)
            cgImage = result.image
        } catch {
            let result = try await generator.image(at: .zero)
            cgImage = result.image
        }

        let utType = useHEIC ? UTType.heic.identifier : UTType.jpeg.identifier
        guard let dest = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            utType as CFString,
            1,
            nil
        ) else {
            throw LivePhotoError.imageWriteFailed
        }

        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.95,
            kCGImagePropertyMakerAppleDictionary: [
                "17": assetIdentifier
            ],
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw LivePhotoError.imageWriteFailed
        }
    }

    // MARK: - 3. Save Paired Resources to System Photo Library

    private static func saveToPhotoLibrary(photoURL: URL, videoURL: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: photoURL, options: nil)

                let videoOptions = PHAssetResourceCreationOptions()
                videoOptions.shouldMoveFile = false
                request.addResource(with: .pairedVideo, fileURL: videoURL, options: videoOptions)
            }) { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(
                        throwing: LivePhotoError.saveFailed(error?.localizedDescription ?? "未知错误")
                    )
                }
            }
        }
    }

    // MARK: - Crop & Orientation Transform Helper

    private static func computeCropTransform(
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform,
        displayWidth: CGFloat,
        displayHeight: CGFloat,
        aspectMode: AspectMode,
        cropXRatio: CGFloat,
        cropYRatio: CGFloat
    ) -> (CGSize, CGAffineTransform) {
        // Normalize preferredTransform so top-left of oriented video is at (0, 0)
        let rect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let normalize = preferredTransform.concatenating(
            CGAffineTransform(translationX: -rect.origin.x, y: -rect.origin.y)
        )

        guard let targetRatio = aspectMode.targetRatio else {
            // Original aspect ratio, cap max dimension at 1920 and ensure even dims
            let maxEdge = max(displayWidth, displayHeight)
            let scale = maxEdge > 1920 ? (1920 / maxEdge) : 1.0
            let outW = max(2, Int(displayWidth * scale) & ~1)
            let outH = max(2, Int(displayHeight * scale) & ~1)
            let finalTransform = normalize.concatenating(CGAffineTransform(scaleX: scale, y: scale))
            return (CGSize(width: outW, height: outH), finalTransform)
        }

        let srcRatio = displayWidth / max(1, displayHeight)
        let cropW: CGFloat
        let cropH: CGFloat
        if srcRatio > targetRatio {
            cropH = displayHeight
            cropW = displayHeight * targetRatio
        } else {
            cropW = displayWidth
            cropH = displayWidth / targetRatio
        }

        let maxX = max(0, displayWidth - cropW)
        let maxY = max(0, displayHeight - cropH)
        let originX = maxX * min(1, max(0, cropXRatio))
        let originY = maxY * min(1, max(0, cropYRatio))

        // Always scale to crisp Full-HD iPhone wallpaper resolution (16-px aligned)
        // so low-res source videos (e.g. 540p/720p) pass iOS 17+ Lock Screen validation
        let targetW: CGFloat = aspectMode == .iphoneLock ? 1168 : 1088
        let scale = targetW / max(1, cropW)
        let outW = max(16, (Int(round(cropW * scale)) / 16) * 16)
        let outH = max(16, (Int(round(cropH * scale)) / 16) * 16)

        let finalTransform = normalize
            .concatenating(CGAffineTransform(translationX: -originX, y: -originY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))

        return (CGSize(width: outW, height: outH), finalTransform)
    }
}
