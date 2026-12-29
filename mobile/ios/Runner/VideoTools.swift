import AVFoundation
import Flutter
import UIKit
import VideoToolbox

// Video probe, frame grab and H.265 compress for video posts (channel familygram/video).
// See docs/design/2026-12-16-video-posts.md §4.
final class VideoTools: NSObject, FlutterStreamHandler {
  private var progressSink: FlutterEventSink?
  private let work = DispatchQueue(label: "familygram.video.work", qos: .userInitiated)
  private var reader: AVAssetReader?
  private var writer: AVAssetWriter?
  private var stopped = false

  static func register(with messenger: FlutterBinaryMessenger) {
    let tools = VideoTools()
    FlutterMethodChannel(name: "familygram/video", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in tools.handle(call, result) }
    FlutterEventChannel(name: "familygram/video/progress", binaryMessenger: messenger)
      .setStreamHandler(tools)
    NotificationCenter.default.addObserver(
      tools, selector: #selector(stopForBackground),
      name: UIScene.didEnterBackgroundNotification, object: nil)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    progressSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    progressSink = nil
    return nil
  }

  // iOS can suspend a background encode at any time; stop cleanly so the user can retry.
  // Also used by the "cancel" call when the user leaves the screen.
  @objc private func stopForBackground() {
    work.async { [weak self] in
      guard let self, self.writer != nil else { return }
      self.stopped = true
      self.reader?.cancelReading()
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    if call.method == "cancel" {
      stopForBackground()
      return result(nil)
    }
    guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
      return result(FlutterError(code: "args", message: "path required", details: nil))
    }
    let url = URL(fileURLWithPath: path)
    switch call.method {
    case "probe":
      work.async { self.reply(result) { try self.probe(url) } }
    case "frames":
      let times = (args["timesMs"] as? [NSNumber])?.map { $0.int64Value } ?? []
      let maxHeight = (args["maxHeight"] as? NSNumber)?.doubleValue ?? 160
      work.async { self.reply(result) { try self.frames(url, times, maxHeight) } }
    case "compress":
      let startMs = (args["startMs"] as? NSNumber)?.int64Value ?? 0
      let durationMs = (args["durationMs"] as? NSNumber)?.int64Value ?? 30_000
      work.async { self.compress(url, startMs, durationMs, result) }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func reply(_ result: @escaping FlutterResult, _ body: () throws -> Any) {
    do {
      let value = try body()
      DispatchQueue.main.async { result(value) }
    } catch {
      DispatchQueue.main.async {
        result(FlutterError(code: "failed", message: error.localizedDescription, details: nil))
      }
    }
  }

  private func fail(_ result: @escaping FlutterResult, _ code: String, _ message: String) {
    DispatchQueue.main.async { result(FlutterError(code: code, message: message, details: nil)) }
  }

  private func displaySize(_ track: AVAssetTrack) -> CGSize {
    let rect = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform)
    return CGSize(width: abs(rect.width), height: abs(rect.height))
  }

  private func probe(_ url: URL) throws -> [String: Any] {
    let asset = AVURLAsset(url: url)
    guard let track = asset.tracks(withMediaType: .video).first, asset.duration.isNumeric else {
      throw NSError(domain: "VideoTools", code: 1, userInfo: [NSLocalizedDescriptionKey: "no playable video track"])
    }
    let size = displaySize(track)
    return [
      "durationMs": Int64(CMTimeGetSeconds(asset.duration) * 1000),
      "width": Int(size.width),
      "height": Int(size.height),
      "hasAudio": !asset.tracks(withMediaType: .audio).isEmpty,
    ]
  }

  private func frames(_ url: URL, _ timesMs: [Int64], _ maxHeight: Double) throws -> [FlutterStandardTypedData] {
    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    gen.appliesPreferredTrackTransform = true
    gen.maximumSize = CGSize(width: maxHeight * 4, height: maxHeight)
    // One frame (the cover) must be exact; the trim strip can use fast nearby frames.
    let tolerance = timesMs.count == 1 ? CMTime.zero : CMTime(value: 1, timescale: 10)
    gen.requestedTimeToleranceBefore = tolerance
    gen.requestedTimeToleranceAfter = tolerance
    return try timesMs.map { ms in
      let image = try gen.copyCGImage(at: CMTime(value: ms, timescale: 1000), actualTime: nil)
      guard let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.85) else {
        throw NSError(domain: "VideoTools", code: 2, userInfo: [NSLocalizedDescriptionKey: "jpeg encode failed"])
      }
      return FlutterStandardTypedData(bytes: jpeg)
    }
  }

  private func compress(_ url: URL, _ startMs: Int64, _ durationMs: Int64, _ result: @escaping FlutterResult) {
    if writer != nil { return fail(result, "busy", "compression already running") }
    let asset = AVURLAsset(url: url)
    let start = CMTime(value: startMs, timescale: 1000)
    guard let vTrack = asset.tracks(withMediaType: .video).first, asset.duration.isNumeric,
          CMTimeCompare(start, asset.duration) < 0 else {
      return fail(result, "failed", "no playable video track in the selected range")
    }
    let maxDuration = CMTimeSubtract(asset.duration, start)
    let duration = CMTimeMinimum(CMTime(value: durationMs, timescale: 1000), maxDuration)
    let range = CMTimeRange(start: start, duration: duration)

    // Display size after the rotation flag, scaled so the short side is 1080 or less; even values for HEVC.
    let display = displaySize(vTrack)
    let scale = min(1, 1080 / min(display.width, display.height))
    let outW = Int((display.width * scale / 2).rounded()) * 2
    let outH = Int((display.height * scale / 2).rounded()) * 2

    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = CMTimeRange(start: .zero, duration: asset.duration)
    let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: vTrack)
    let pt = vTrack.preferredTransform
    let rotated = CGRect(origin: .zero, size: vTrack.naturalSize).applying(pt)
    layer.setTransform(
      pt.concatenating(CGAffineTransform(translationX: -rotated.origin.x, y: -rotated.origin.y))
        .concatenating(CGAffineTransform(scaleX: scale, y: scale)),
      at: .zero)
    instruction.layerInstructions = [layer]

    // 709 on the composition converts HDR/10-bit sources to SDR; writer tags alone do not.
    let composition = AVMutableVideoComposition()
    composition.renderSize = CGSize(width: outW, height: outH)
    composition.frameDuration = CMTime(value: 1, timescale: 30)
    composition.instructions = [instruction]
    composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

    let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("video-\(UUID().uuidString).mp4")
    do {
      let reader = try AVAssetReader(asset: asset)
      reader.timeRange = range
      let vOut = AVAssetReaderVideoCompositionOutput(
        videoTracks: [vTrack],
        videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
      vOut.videoComposition = composition
      vOut.alwaysCopiesSampleData = false
      reader.add(vOut)

      var aOut: AVAssetReaderTrackOutput?
      if let aTrack = asset.tracks(withMediaType: .audio).first {
        let out = AVAssetReaderTrackOutput(track: aTrack, outputSettings: [
          AVFormatIDKey: kAudioFormatLinearPCM,
          AVSampleRateKey: 44_100,
          AVNumberOfChannelsKey: 2,
          AVLinearPCMBitDepthKey: 16,
          AVLinearPCMIsFloatKey: false,
          AVLinearPCMIsBigEndianKey: false,
          AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(out)
        aOut = out
      }

      let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
      writer.shouldOptimizeForNetworkUse = true
      let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.hevc,
        AVVideoWidthKey: outW,
        AVVideoHeightKey: outH,
        AVVideoCompressionPropertiesKey: [
          AVVideoAverageBitRateKey: 6_000_000,
          AVVideoMaxKeyFrameIntervalDurationKey: 2,
          AVVideoMaxKeyFrameIntervalKey: 60,
          AVVideoExpectedSourceFrameRateKey: 30,
          AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main_AutoLevel as String,
        ],
        AVVideoColorPropertiesKey: [
          AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
          AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
          AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
      ])
      vIn.expectsMediaDataInRealTime = false
      guard writer.canAdd(vIn) else { return fail(result, "unsupported", "HEVC writer input not supported") }
      writer.add(vIn)
      var aIn: AVAssetWriterInput?
      if aOut != nil {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC,
          AVNumberOfChannelsKey: 2,
          AVSampleRateKey: 44_100,
          AVEncoderBitRateKey: 128_000,
        ])
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        aIn = input
      }

      self.reader = reader
      self.writer = writer
      stopped = false
      guard reader.startReading(), writer.startWriting() else {
        return finish(result, outURL, error: reader.error ?? writer.error)
      }
      writer.startSession(atSourceTime: start)

      let group = DispatchGroup()
      let total = max(CMTimeGetSeconds(duration), 0.001)
      pump(vIn, vOut, group, "familygram.video.v") { [weak self] pts in
        let p = min(max((CMTimeGetSeconds(pts) - CMTimeGetSeconds(start)) / total, 0), 1)
        DispatchQueue.main.async { self?.progressSink?(p) }
      }
      if let aIn, let aOut { pump(aIn, aOut, group, "familygram.video.a", nil) }
      group.notify(queue: work) { [weak self] in
        guard let self else { return }
        if self.stopped || reader.status == .failed || reader.status == .cancelled {
          writer.cancelWriting()
          self.finish(result, outURL, error: reader.error, stopped: self.stopped)
          return
        }
        writer.finishWriting {
          self.work.async {
            guard writer.status == .completed else {
              return self.finish(result, outURL, error: writer.error)
            }
            self.reader = nil
            self.writer = nil
            DispatchQueue.main.async {
              result([
                "path": outURL.path,
                "width": outW,
                "height": outH,
                "durationMs": Int64(CMTimeGetSeconds(duration) * 1000),
                "codec": "hevc",
              ])
            }
          }
        }
      }
    } catch {
      finish(result, outURL, error: error)
    }
  }

  private func pump(
    _ input: AVAssetWriterInput, _ output: AVAssetReaderOutput, _ group: DispatchGroup,
    _ label: String, _ onSample: ((CMTime) -> Void)?
  ) {
    group.enter()
    var done = false
    input.requestMediaDataWhenReady(on: DispatchQueue(label: label)) {
      while input.isReadyForMoreMediaData && !done {
        guard let buffer = output.copyNextSampleBuffer(), input.append(buffer) else {
          done = true
          input.markAsFinished()
          group.leave()
          return
        }
        onSample?(CMSampleBufferGetPresentationTimeStamp(buffer))
      }
    }
  }

  private func finish(_ result: @escaping FlutterResult, _ outURL: URL, error: Error?, stopped: Bool = false) {
    reader?.cancelReading()
    reader = nil
    writer = nil
    try? FileManager.default.removeItem(at: outURL)
    if stopped {
      fail(result, "stopped", "Video preparation stopped. Try again.")
    } else {
      fail(result, "failed", error?.localizedDescription ?? "video compression failed")
    }
  }
}
