import AVFoundation
import os

// Session changes and all sample callbacks run on the same serial dispatch queue.
final class VoiceCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate,
  @unchecked Sendable
{
  private let queue = DispatchQueue(label: "Pim.VoiceCapture", qos: .userInitiated)
  private let session = AVCaptureSession()
  private var sink: VoiceSpeechSession.Audio.Continuation?
  private var observers: [NSObjectProtocol] = []
  private var watchdog: DispatchSourceTimer?
  static func device(id: String?) -> AVCaptureDevice? {
    guard let id else { return AVCaptureDevice.default(for: .audio) }
    guard let device = AVCaptureDevice(uniqueID: id), device.isConnected,
      device.hasMediaType(.audio)
    else { return nil }
    return device
  }

  static func open(_ id: String?) async throws -> VoiceSpeechSession.Recording {
    guard let uid = device(id: id)?.uniqueID else { throw VoiceSpeechError.microphoneUnavailable }
    guard await AVCaptureDevice.requestAccess(for: .audio) else {
      throw VoiceSpeechError.microphonePermission
    }
    try Task.checkCancellation()
    let recorder = VoiceCapture()
    return recording(
      on: recorder.queue,
      prepare: { sink in
        guard let device = device(id: uid), let input = try? AVCaptureDeviceInput(device: device)
        else { throw VoiceSpeechError.microphoneUnavailable }
        try recorder.prepare(input, sink: sink)
      },
      start: { recorder.session.startRunning() }, stop: { recorder.stop() })
  }

  static func recording(
    on queue: DispatchQueue,
    prepare: @escaping @Sendable (VoiceSpeechSession.Audio.Continuation) throws -> Void,
    start: @escaping @Sendable () -> Void, stop: @escaping @Sendable () -> Void
  ) -> VoiceSpeechSession.Recording {
    let recording = VoiceSpeechSession.Audio.makeStream(bufferingPolicy: .bufferingOldest(100))
    let sink = recording.continuation
    let terminated = OSAllocatedUnfairLock(initialState: false)
    sink.onTermination = { _ in
      // A queued stop alone cannot interrupt device preparation on this same queue.
      terminated.withLock { $0 = true }
      queue.async(execute: stop)
    }
    queue.async {
      guard !terminated.withLock({ $0 }) else { return }
      do {
        try prepare(sink)
        if !terminated.withLock({ $0 }) { start() }
      } catch {
        sink.finish(throwing: error)
      }
    }
    return recording
  }

  private func prepare(
    _ input: AVCaptureDeviceInput, sink: VoiceSpeechSession.Audio.Continuation
  ) throws {
    let output = AVCaptureAudioDataOutput()
    output.audioSettings = [
      AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
    ]
    guard session.canAddInput(input) else { throw VoiceSpeechError.microphoneUnavailable }
    session.addInput(input)
    guard session.canAddOutput(output) else { throw VoiceSpeechError.microphoneUnavailable }
    self.sink = sink
    session.addOutput(output)
    output.setSampleBufferDelegate(self, queue: queue)
    for name in [
      AVCaptureSession.runtimeErrorNotification, AVCaptureSession.didStopRunningNotification,
    ] {
      observers.append(
        NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) {
          [weak self] _ in self?.fail()
        })
    }
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.setEventHandler { [weak self] in self?.fail() }
    timer.schedule(deadline: .now() + 5)
    timer.resume()
    watchdog = timer
  }

  private func fail() {
    queue.async { self.sink?.finish(throwing: VoiceSpeechError.microphoneUnavailable) }
  }

  private func stop() {
    watchdog?.cancel()
    watchdog = nil
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    sink = nil
    session.stopRunning()
  }

  func captureOutput(
    _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    guard let sink else { return }
    guard let clock = session.synchronizationClock, sampleBuffer.numSamples > 0,
      let data = sampleBuffer.dataBuffer,
      let format = sampleBuffer.formatDescription?.audioStreamBasicDescription,
      format.mSampleRate == 16_000, format.mChannelsPerFrame == 1,
      format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
      data.dataLength == sampleBuffer.numSamples * MemoryLayout<Float>.size
    else {
      fail()
      return
    }
    let start = clock.convertTime(sampleBuffer.presentationTimeStamp, to: CMClockGetHostTimeClock())
    guard start.isNumeric else {
      fail()
      return
    }
    var samples = [Float](repeating: 0, count: sampleBuffer.numSamples)
    let status = samples.withUnsafeMutableBytes { target in
      CMBlockBufferCopyDataBytes(
        data, atOffset: 0, dataLength: target.count, destination: target.baseAddress!)
    }
    guard status == noErr else {
      fail()
      return
    }
    watchdog?.schedule(deadline: .now() + 5)
    let duration = CMTime(value: Int64(samples.count), timescale: 16_000)
    let chunk = VoiceAudioChunk(
      time: CMTimeRange(start: start, duration: duration), samples: samples)
    if case .dropped = sink.yield(chunk) { fail() }
  }
}
