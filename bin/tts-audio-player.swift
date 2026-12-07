import AVFoundation
import Foundation

private enum PlaybackError: LocalizedError {
    case invalidAudio(String)
    case formatChanged
    case timedOut

    var errorDescription: String? {
        switch self {
        case .invalidAudio(let path): return "Cannot read WAV audio from \(path)"
        case .formatChanged: return "WAV format changed between sentences"
        case .timedOut: return "Timed out waiting for TTS playback to finish"
        }
    }
}

private func playQueue() throws {
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    let playback = DispatchGroup()
    var format: AVAudioFormat?
    var duration = 0.0
    defer { engine.stop() }

    while let path = readLine() {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        guard file.length > 0, file.length <= Int64(UInt32.max),
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)
              ) else {
            throw PlaybackError.invalidAudio(path)
        }
        try file.read(into: buffer)

        if let format {
            guard format == buffer.format else { throw PlaybackError.formatChanged }
        } else {
            format = buffer.format
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
            try engine.start()
        }

        duration += Double(buffer.frameLength) / buffer.format.sampleRate
        playback.enter()
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
            playback.leave()
        }
        if !player.isPlaying {
            player.play()
        }
    }

    guard playback.wait(timeout: .now() + duration + 5) == .success else {
        throw PlaybackError.timedOut
    }
}

do {
    try playQueue()
} catch {
    FileHandle.standardError.write(Data("tts-audio-player: \(error.localizedDescription)\n".utf8))
    exit(1)
}
