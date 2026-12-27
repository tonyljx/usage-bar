// The receipt printer's sounds, made in code from noise and a square wave (no recorded samples,
// nothing to license). Same recipe as the prototype (prototype/public/bill.js):
// - motor: a low buzz while the paper moves;
// - tick: one step of the paper feed, a short burst of band-passed noise;
// - tear: the paper torn off the cutter, a rising noise sweep ending in a click;
// - detent: a faint click when a pull passes the reprint point.
// Plays only when 设置 › 账单音效 is on and macOS's "Play user interface sound effects" is on.
//
// Nothing here runs on the main thread: starting the audio hardware can take a hundred
// milliseconds, which would stall the printing animation. A whole print (motor, every tick, the
// tear) is rendered as one buffer and played once, so the animation's steps never touch audio.
import AVFoundation
import Foundation

final class ReceiptSound: @unchecked Sendable {
  static let shared = ReceiptSound()
  static let settingKey = "billSound"
  private static let master: Float = 0.5
  private static let rate = 44_100.0

  /// Owns everything below; nothing is touched from another thread.
  private let queue = DispatchQueue(label: "local.usagebar.receipt-sound", qos: .userInitiated)
  private let engine = AVAudioEngine()
  private let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
  private let printPlayer = AVAudioPlayerNode()
  private var effectPlayers: [AVAudioPlayerNode] = []
  private var nextEffect = 0
  private var effects: (tear: AVAudioPCMBuffer, click: AVAudioPCMBuffer)?
  private var idleStop: DispatchWorkItem?

  private init() {}

  /// 设置 › 账单音效 (on unless turned off) and the system's UI sound effects setting. Read once
  /// per sound, on the caller's thread.
  static var isEnabled: Bool {
    let mine = UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true
    let system = CFPreferencesCopyAppValue("com.apple.sound.uiaudio.enabled" as CFString, kCFPreferencesAnyApplication) as? Int ?? 1
    return mine && system != 0
  }

  /// Starts the engine ahead of a print, so the first one is not late. Call when the bill opens.
  func prepare() {
    guard Self.isEnabled else { return }
    queue.async { _ = self.start(idleAfter: 4) }
  }

  /// One print: the motor runs until `tearAt` (seconds from now), a tick lands at each of
  /// `ticks`, and the tear at `tearAt`. Rendered off the main thread and played as one sound.
  func printing(ticks: [Double], tearAt: Double) {
    guard Self.isEnabled else { return }
    queue.async {
      let buffer = Synth.buffer(self.format, length: tearAt + 0.25) { track in
        track.motor(duration: tearAt)
        for t in ticks { track.burst(at: t, dur: 0.016, freq: 2300 + .random(in: 0...900), q: 1.6, gain: 0.07) }
        Synth.tear(track, at: tearAt)
      }
      guard self.start(idleAfter: tearAt + 2) else { return }
      self.printPlayer.stop()
      self.printPlayer.scheduleBuffer(buffer)
      self.printPlayer.play()
    }
  }

  /// The print stopped early (the page closed): silence it.
  func stopPrinting() {
    queue.async { self.printPlayer.stop() }
  }

  func tearOff() { effect { $0.tear } }
  func click() { effect { $0.click } }

  private func effect(_ pick: @escaping ((tear: AVAudioPCMBuffer, click: AVAudioPCMBuffer)) -> AVAudioPCMBuffer) {
    guard Self.isEnabled else { return }
    queue.async {
      guard self.start(idleAfter: 2) else { return }
      if self.effects == nil {
        self.effects = (
          Synth.buffer(self.format, length: 0.18) { Synth.tear($0, at: 0) },
          Synth.buffer(self.format, length: 0.03) { $0.burst(dur: 0.01, freq: 5200, q: 4, gain: 0.05) }
        )
      }
      // Two players in turn, so a sound never cuts off the one before it.
      let player = self.effectPlayers[self.nextEffect]
      self.nextEffect = (self.nextEffect + 1) % self.effectPlayers.count
      player.scheduleBuffer(pick(self.effects!), at: nil, options: .interrupts)
      player.play()
    }
  }

  /// Starts the engine (on the queue) and stops it `idleAfter` seconds after the last sound, so
  /// a menu-bar app does not keep the audio hardware awake.
  private func start(idleAfter: Double) -> Bool {
    if effectPlayers.isEmpty {
      for player in [printPlayer, AVAudioPlayerNode(), AVAudioPlayerNode()] {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        if player !== printPlayer { effectPlayers.append(player) }
      }
      engine.mainMixerNode.outputVolume = Self.master
    }
    idleStop?.cancel()
    let stop = DispatchWorkItem { [weak self] in self?.engine.stop() }
    idleStop = stop
    queue.asyncAfter(deadline: .now() + idleAfter, execute: stop)
    if engine.isRunning { return true }
    do { try engine.start() } catch { return false }
    return true
  }
}

// MARK: - Synthesis

/// Writes sounds into a buffer: band-passed noise bursts and a low-passed square wave, with the
/// same envelopes as the Web Audio version.
/// Writes sounds into a buffer: band-passed noise bursts and a low-passed square wave, with the
/// same envelopes as the Web Audio version.
private enum Synth {
  final class Track {
    let rate: Double
    var samples: [Float]
    init(rate: Double, length: Double) {
      self.rate = rate
      samples = Array(repeating: 0, count: Int(length * rate))
    }

    /// Noise through a band-pass filter whose centre slides from `freq` to `to`; 2 ms attack,
    /// exponential tail.
    func burst(at: Double = 0, dur: Double, freq: Double, to: Double? = nil, q: Double, gain: Double) {
      let start = Int(at * rate), count = Int(dur * rate)
      var filter = Biquad()
      for i in 0..<count where start + i < samples.count {
        let t = Double(i) / rate
        let centre = freq * pow((to ?? freq) / freq, t / dur)
        filter.bandPass(freq: centre, q: q, rate: rate)
        let envelope = t < 0.002 ? 0.0001 * pow(gain / 0.0001, t / 0.002) : gain * pow(0.0001 / gain, (t - 0.002) / (dur - 0.002))
        samples[start + i] += Float(filter.process(Double.random(in: -1...1)) * envelope)
      }
    }

    /// The feed motor: a 118 Hz square wave under a 520 Hz low-pass, faded in over 60 ms and out
    /// over 80 ms after `duration`.
    func motor(duration: Double) {
      var filter = Biquad()
      filter.lowPass(freq: 520, q: 0.707, rate: rate)
      for i in samples.indices {
        let t = Double(i) / rate
        let level = t < 0.06 ? t / 0.06 : t > duration ? max(0, 1 - (t - duration) / 0.08) : 1
        if level == 0 && t > duration { break }
        let square = sin(2 * .pi * 118 * t) >= 0 ? 1.0 : -1.0
        samples[i] += Float(filter.process(square) * 0.018 * level)
      }
    }
  }

  /// The tear: a rising sweep, then the click of the cutter.
  static func tear(_ track: Track, at: Double) {
    track.burst(at: at, dur: 0.15, freq: 1400, to: 5600, q: 0.9, gain: 0.11)
    track.burst(at: at + 0.14, dur: 0.012, freq: 4200, q: 3, gain: 0.09)
  }

  static func buffer(_ format: AVAudioFormat, length: Double, _ draw: (Track) -> Void) -> AVAudioPCMBuffer {
    let track = Track(rate: format.sampleRate, length: length)
    draw(track)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(track.samples.count))!
    buffer.frameLength = buffer.frameCapacity
    track.samples.withUnsafeBufferPointer { source in
      buffer.floatChannelData![0].update(from: source.baseAddress!, count: source.count)
    }
    return buffer
  }
}

/// RBJ cookbook biquad (the filters Web Audio uses).
private struct Biquad {
  private var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
  private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

  /// Constant 0 dB peak gain.
  mutating func bandPass(freq: Double, q: Double, rate: Double) {
    let w = 2 * Double.pi * min(freq, rate * 0.45) / rate, alpha = sin(w) / (2 * q), a0 = 1 + alpha
    b0 = alpha / a0; b1 = 0; b2 = -alpha / a0; a1 = -2 * cos(w) / a0; a2 = (1 - alpha) / a0
  }

  mutating func lowPass(freq: Double, q: Double, rate: Double) {
    let w = 2 * Double.pi * freq / rate, alpha = sin(w) / (2 * q), c = cos(w), a0 = 1 + alpha
    b0 = (1 - c) / 2 / a0; b1 = (1 - c) / a0; b2 = (1 - c) / 2 / a0; a1 = -2 * c / a0; a2 = (1 - alpha) / a0
  }

  mutating func process(_ x: Double) -> Double {
    let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
    x2 = x1; x1 = x; y2 = y1; y1 = y
    return y
  }
}
