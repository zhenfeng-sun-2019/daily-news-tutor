import AVFoundation
import Flutter
import UIKit

class NativeMicRecorder {
  private let channel: FlutterMethodChannel
  private var engine: AVAudioEngine?
  private var pcmData = Data()
  private var outputPath: String?
  private var isRecording = false
  private var lastLevelSent: TimeInterval = 0
  private let targetSampleRate: Double = 16000
  private let lock = NSLock()

  init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  func hasPermission(completion: @escaping (Bool) -> Void) {
    let session = AVAudioSession.sharedInstance()
    switch session.recordPermission {
    case .granted:
      completion(true)
    case .undetermined:
      session.requestRecordPermission { granted in
        DispatchQueue.main.async { completion(granted) }
      }
    default:
      completion(false)
    }
  }

  func start(path: String, result: @escaping FlutterResult) {
    stopInternal()

    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(
        .playAndRecord,
        mode: .default,
        options: [.defaultToSpeaker, .allowBluetooth]
      )
      try session.setActive(true, options: .notifyOthersOnDeactivation)
    } catch {
      result(FlutterError(
        code: "SESSION_ERR",
        message: "无法配置 iOS 音频会话：\(error.localizedDescription)",
        details: nil
      ))
      return
    }

    let engine = AVAudioEngine()
    let inputNode = engine.inputNode
    let inputFormat = inputNode.outputFormat(forBus: 0)

    if inputFormat.sampleRate <= 0 || inputFormat.channelCount == 0 {
      result(FlutterError(
        code: "NO_INPUT",
        message: "未检测到可用的麦克风输入设备。",
        details: nil
      ))
      return
    }

    guard let targetFormat = AVAudioFormat(
      commonFormat: .pcmFormatInt16,
      sampleRate: targetSampleRate,
      channels: 1,
      interleaved: true
    ) else {
      result(FlutterError(code: "FMT_ERR", message: "无法创建 16kHz PCM 格式。", details: nil))
      return
    }

    guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
      result(FlutterError(code: "CONV_ERR", message: "无法初始化音频重采样器。", details: nil))
      return
    }

    lock.lock()
    pcmData = Data()
    outputPath = path
    isRecording = true
    lastLevelSent = 0
    lock.unlock()

    inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
      guard let self = self else { return }
      let ratio = self.targetSampleRate / inputFormat.sampleRate
      let outCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
      guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
        return
      }

      var inputSupplied = false
      var convError: NSError?
      let status = converter.convert(to: converted, error: &convError) { _, outStatus in
        if inputSupplied {
          outStatus.pointee = .noDataNow
          return nil
        }
        inputSupplied = true
        outStatus.pointee = .haveData
        return buffer
      }

      if status == .error || convError != nil || converted.frameLength == 0 {
        return
      }

      let frameCount = Int(converted.frameLength)
      guard let int16Ptr = converted.int16ChannelData?[0] else { return }
      let byteCount = frameCount * MemoryLayout<Int16>.size
      let chunk = Data(bytes: int16Ptr, count: byteCount)

      var sumSq: Double = 0
      let step = max(1, frameCount / 128)
      var counted = 0
      var i = 0
      while i < frameCount {
        let s = Double(int16Ptr[i]) / 32768.0
        sumSq += s * s
        counted += 1
        i += step
      }
      let rms = sqrt(sumSq / Double(max(1, counted)))
      let level = min(1.0, max(0.0, rms * 5.2))

      self.lock.lock()
      if self.isRecording {
        self.pcmData.append(chunk)
        let now = Date().timeIntervalSince1970
        let shouldSend = (now - self.lastLevelSent) >= 0.075
        if shouldSend {
          self.lastLevelSent = now
        }
        self.lock.unlock()
        if shouldSend {
          DispatchQueue.main.async {
            self.channel.invokeMethod("onLevel", arguments: level)
          }
        }
      } else {
        self.lock.unlock()
      }
    }

    do {
      engine.prepare()
      try engine.start()
      self.engine = engine
      result(true)
    } catch {
      inputNode.removeTap(onBus: 0)
      lock.lock()
      isRecording = false
      lock.unlock()
      result(FlutterError(code: "START_ERR", message: "无法启动麦克风：\(error.localizedDescription)", details: nil))
    }
  }

  func stop(result: @escaping FlutterResult) {
    let (rawData, path) = stopInternal()
    // Ensure speaker playback works loudly after stopping recording.
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    try? AVAudioSession.sharedInstance().setActive(true)

    guard let outPath = path, !rawData.isEmpty else {
      result([
        "path": path ?? "",
        "bytes": rawData.count,
        "durationSec": 0.0,
      ])
      return
    }

    let data = Self.normalizePcm16(rawData)
    let wavData = Self.wrapWavHeader(pcm: data, sampleRate: UInt32(targetSampleRate), channels: 1)
    do {
      let fileURL = URL(fileURLWithPath: outPath)
      try FileManager.default.createDirectory(
        at: fileURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      try wavData.write(to: fileURL, options: .atomic)
      let duration = Double(data.count) / (targetSampleRate * 2.0)
      result([
        "path": outPath,
        "bytes": data.count,
        "durationSec": duration,
      ])
    } catch {
      result(FlutterError(code: "WRITE_ERR", message: "写入 WAV 失败：\(error.localizedDescription)", details: nil))
    }
  }

  @discardableResult
  private func stopInternal() -> (Data, String?) {
    if let eng = engine {
      eng.inputNode.removeTap(onBus: 0)
      eng.stop()
      engine = nil
    }
    lock.lock()
    isRecording = false
    let captured = pcmData
    let path = outputPath
    pcmData = Data()
    outputPath = nil
    lock.unlock()
    return (captured, path)
  }

  private static func normalizePcm16(_ pcm: Data) -> Data {
    let sampleCount = pcm.count / 2
    guard sampleCount > 0 else { return pcm }

    var out = pcm
    out.withUnsafeMutableBytes { rawBuf in
      guard let samples = rawBuf.bindMemory(to: Int16.self).baseAddress else { return }
      var peak: Int32 = 0
      for i in 0..<sampleCount {
        let v = abs(Int32(samples[i]))
        if v > peak { peak = v }
      }
      guard peak > 120 else { return }

      let targetPeak: Double = 32767.0 * 0.708
      let gain = min(6.0, max(1.0, targetPeak / Double(peak)))
      if gain <= 1.05 { return }

      for i in 0..<sampleCount {
        let scaled = (Double(samples[i]) * gain) / 32767.0
        let limited = abs(scaled) > 0.95 ? tanh(scaled) : scaled
        let clamped = max(-32767.0, min(32767.0, limited * 32767.0))
        samples[i] = Int16(clamped)
      }
    }
    return out
  }

  private static func wrapWavHeader(pcm: Data, sampleRate: UInt32, channels: UInt16) -> Data {
    var header = Data()
    let dataSize = UInt32(pcm.count)
    let byteRate = sampleRate * UInt32(channels) * 2
    let blockAlign = channels * 2
    let bitsPerSample: UInt16 = 16
    let chunkSize: UInt32 = 36 + dataSize
    let subchunk1Size: UInt32 = 16
    let audioFormat: UInt16 = 1

    func appendLE<T: FixedWidthInteger>(_ val: T) {
      var le = val.littleEndian
      withUnsafeBytes(of: &le) { header.append(contentsOf: $0) }
    }

    header.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // RIFF
    appendLE(chunkSize)
    header.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // WAVE
    header.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // fmt 
    appendLE(subchunk1Size)
    appendLE(audioFormat)
    appendLE(channels)
    appendLE(sampleRate)
    appendLE(byteRate)
    appendLE(blockAlign)
    appendLE(bitsPerSample)
    header.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // data
    appendLE(dataSize)
    header.append(pcm)
    return header
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var micRecorder: NativeMicRecorder?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: "daily_news_tutor/recorder",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    let recorder = NativeMicRecorder(channel: channel)
    self.micRecorder = recorder

    channel.setMethodCallHandler { [weak recorder] call, result in
      guard let recorder = recorder else {
        result(FlutterError(code: "DEALLOC", message: "Recorder unavailable", details: nil))
        return
      }
      switch call.method {
      case "hasPermission":
        recorder.hasPermission { granted in result(granted) }
      case "start":
        let args = call.arguments as? [String: Any]
        guard let path = args?["path"] as? String, !path.isEmpty else {
          result(FlutterError(code: "BAD_ARGS", message: "Missing path", details: nil))
          return
        }
        recorder.start(path: path, result: result)
      case "stop":
        recorder.stop(result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
