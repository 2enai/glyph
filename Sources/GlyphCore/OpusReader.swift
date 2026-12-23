import AVFoundation

/// Turns Opus packets of 20 ms into mono 16 kHz samples, with the decoder that comes with macOS.
public final class OpusReader {
    private static let packetSamples = 320
    private let opus: AVAudioFormat, pcm: AVAudioFormat
    private let converter: AVAudioConverter

    public init?() {
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 960,
            mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        guard let opus = AVAudioFormat(streamDescription: &description),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: opus, to: pcm) else { return nil }
        (self.opus, self.pcm, self.converter) = (opus, pcm, converter)
    }

    /// An empty packet stands for one that got lost, and becomes silence.
    public func samples(from packets: [Data]) -> [Float] { packets.flatMap(samples) }

    private func samples(from packet: Data) -> [Float] {
        let silence = [Float](repeating: 0, count: Self.packetSamples)
        guard !packet.isEmpty, let out = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 1_024) else { return silence }
        let input = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: packet.count)
        packet.copyBytes(to: input.data.assumingMemoryBound(to: UInt8.self), count: packet.count)
        input.byteLength = UInt32(packet.count)
        input.packetCount = 1
        input.packetDescriptions?[0] = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
        var isFed = false
        let status = converter.convert(to: out, error: nil) { _, status in
            status.pointee = isFed ? .noDataNow : .haveData
            defer { isFed = true }
            return isFed ? nil : input
        }
        guard status != .error, let data = out.floatChannelData?[0] else { return silence }
        return Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
    }
}
