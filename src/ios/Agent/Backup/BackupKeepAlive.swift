import AVFoundation
import UIKit

private let logger = AppLogger(category: "Backup")

/// Keeps a running backup alive when the app is not in the foreground.
@MainActor
enum BackupKeepAlive {

    private static var player: AVAudioPlayer?
    private static var activated = false

    /// Whether the keep-alive session is currently held.
    static var isActive: Bool { activated }

    /// Begin holding the app alive in the background.
    static func begin() {
        guard !activated else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            guard let data = silentLoopWAV() else {
                logger.warning("[Backup] keep-alive: could not build silent audio — background time not extended")
                return
            }
            let p = try AVAudioPlayer(data: data)
            p.numberOfLoops = -1
            p.volume = 0
            p.play()
            player = p
            activated = true
            logger.info("[Backup] keep-alive: audio session active — backup continues in the background")
        } catch {
            logger.warning("[Backup] keep-alive: could not start audio session: \(error.localizedDescription)")
        }
    }

    /// Release the session.
    static func end() {
        guard activated else { return }
        player?.stop()
        player = nil
        activated = false
        do {
            try AVAudioSession.sharedInstance().setActive(
                false, options: [.notifyOthersOnDeactivation])
        } catch {
            logger.warning("[Backup] keep-alive: could not deactivate audio session: \(error.localizedDescription)")
        }
        logger.info("[Backup] keep-alive: audio session released")
    }

    /// A minimal valid WAV carrying one second of silence.
    private static func silentLoopWAV() -> Data? {
        let sampleRate = 44100
        let channels = 1
        let bitsPerSample = 16
        let seconds = 1
        let frameCount = sampleRate * seconds
        let dataBytes = frameCount * channels * bitsPerSample / 8
        let byteRate = sampleRate * channels * bitsPerSample / 8
        let blockAlign = channels * bitsPerSample / 8

        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }

        d.append(contentsOf: Array("RIFF".utf8))
        u32(36 + dataBytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8))
        u32(16)
        u16(1)
        u16(channels)
        u32(sampleRate)
        u32(byteRate)
        u16(blockAlign)
        u16(bitsPerSample)
        d.append(contentsOf: Array("data".utf8))
        u32(dataBytes)
        d.append(Data(count: dataBytes))
        return d
    }
}

/// "Keep the screen awake so the backup can finish.".
@MainActor
enum BackupScreenAwake {

    /// The backup's OWN lease.
    static var isEnabled: Bool { IdleTimerLease.isHeld(.backup) }

    static func set(_ on: Bool) {
        IdleTimerLease.set(.backup, held: on, reason: "backup")
        logger.info("[Backup] screen-awake \(on ? "ENABLED" : "disabled")")
    }
}
