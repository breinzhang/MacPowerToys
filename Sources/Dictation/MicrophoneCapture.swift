import AVFoundation
import Foundation
import Synchronization

final class DictationPCMConverter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "MacPowerToys.Dictation.PCM")
    private struct Buffer {
        var pending: [Packet] = []
        var convertingOrDelivering = 0
    }

    private let packets = Mutex<Buffer?>(Buffer())
    private let inputFormat: AVAudioFormat
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private let deliver: @MainActor @Sendable ([Int16]?, Double) -> Void

    init?(input: AVAudioFormat, deliver: @escaping @MainActor @Sendable ([Int16]?, Double) -> Void) {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000,
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: format) else { return nil }
        inputFormat = input
        output = format
        self.converter = converter
        self.deliver = deliver
    }

    private struct Packet: @unchecked Sendable {
        let buffer: AVAudioPCMBuffer
    }

    var tap: AVAudioNodeTapBlock {
        { [self] buffer, _ in enqueue(buffer) }
    }

    func enqueue(_ input: AVAudioPCMBuffer) {
        guard input.frameLength > 0, input.format == inputFormat,
              let copy = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: input.frameLength),
              let source = input.floatChannelData, let destination = copy.floatChannelData else {
            DispatchQueue.main.async { self.deliver(nil, 0) }
            return
        }
        copy.frameLength = input.frameLength
        for channel in 0..<Int(input.format.channelCount) {
            destination[channel].update(from: source[channel], count: Int(input.frameLength))
        }
        let packet = Packet(buffer: copy)
        packets.withLock { buffer in
            guard let count = buffer?.pending.count, let active = buffer?.convertingOrDelivering,
                  count + active < 32 else { return }
            buffer?.pending.append(packet)
            queue.async {
                let next = self.packets.withLock { state -> Packet? in
                    state?.convertingOrDelivering += 1
                    return state?.pending.removeFirst()
                }
                guard let next else { return }
                self.convert(next)
            }
        }
    }

    func cancel() {
        packets.withLock { $0 = nil }
    }

    private func convert(_ packet: Packet?) {
        let length = Double(packet?.buffer.frameLength ?? 0)
        let frames = AVAudioFrameCount(ceil(length * 16000 / converter.inputFormat.sampleRate)) + 1024
        guard let buffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: frames) else {
            publish(nil, rms: 0, consumed: packet != nil)
            return
        }
        var supplied = false
        let status = converter.convert(to: buffer, error: nil) { _, state in
            guard let packet else { state.pointee = .endOfStream; return nil }
            guard !supplied else { state.pointee = .noDataNow; return nil }
            supplied = true
            state.pointee = .haveData
            return packet.buffer
        }
        let samples = buffer.int16ChannelData.map { Array(UnsafeBufferPointer(start: $0[0], count: Int(buffer.frameLength))) }
        let power = samples?.reduce(0.0) { sum, sample in
            let normalized = Double(sample) / 32768
            return sum + normalized * normalized
        } ?? 0
        let rms = sqrt(power / Double(max(1, buffer.frameLength)))
        publish(status == .error ? nil : samples, rms: rms, consumed: packet != nil)
    }

    private func publish(_ samples: [Int16]?, rms: Double, consumed: Bool) {
        DispatchQueue.main.async {
            let active = self.packets.withLock { state in
                if consumed { state?.convertingOrDelivering -= 1 }
                return state != nil
            }
            if active { self.deliver(samples, rms) }
        }
    }

    func drain(_ completion: @escaping @MainActor @Sendable () -> Void) {
        queue.async {
            self.convert(nil)
            DispatchQueue.main.async(execute: completion)
        }
    }
}

@MainActor final class MicrophoneCapture {
    private let engine = AVAudioEngine()
    private var converter: DictationPCMConverter?
    private var observer: NSObjectProtocol?
    var running: Bool { engine.isRunning }

    func start(deliver: @escaping @MainActor @Sendable ([Int16]?, Double) -> Void) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, !format.isInterleaved,
              format.commonFormat == .pcmFormatFloat32,
              let converter = DictationPCMConverter(input: format, deliver: deliver) else { throw DictationError.device }
        self.converter = converter
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                           object: engine, queue: .main) { _ in
            Task { @MainActor in deliver(nil, 0) }
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: converter.tap)
        try engine.start()
    }

    func stop(drain: (@MainActor @Sendable () -> Void)?) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard let converter else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.converter = nil
        if let drain { converter.drain(drain) } else { converter.cancel() }
    }
}
