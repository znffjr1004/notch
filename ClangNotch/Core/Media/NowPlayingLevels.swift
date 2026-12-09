import Accelerate
import Combine
import CoreAudio
import Foundation
import os

/// 음파 막대는 재생 중인 소리를 따라간다: 소리를 내는 프로세스(Now Playing 클라이언트의 pid,
/// 영상이면 Safari의 WebKit.GPU)에 건 읽기 전용 Core Audio 탭, FFT에서 얻은
/// 여섯 대역, 초당 20회.
///
/// 앱별 볼륨의 탭과 달리 읽기 전용이다: 프로세스는 이전처럼(음소거 없이) 계속 재생하고,
/// 탭의 aggregate 기기에는 출력 기기가 없으므로 스피커나 헤드폰으로는 아무것도
/// 가지 않는다. 볼륨 탭은 실제 오디오가 AirPods로 흘러가자 다른 앱의 블루투스 마이크를 망가뜨렸으므로
/// (2026-08-08), 출력이 블루투스이고 어떤 앱이 마이크를 잡고 있으면
/// 이 탭은 아예 만들지 않고 막대는 저 혼자 움직인다.
@MainActor
final class NowPlayingLevels {
    static let shared = NowPlayingLevels()

    /// 0…1의 여섯 레벨(낮은 음에서 높은 음), 아무것도 읽지 않으면 nil (그러면 막대는 저 혼자 움직인다).
    let bands = CurrentValueSubject<[Float]?, Never>(nil)

    private var tap: LevelTap?
    private var pid: pid_t?
    private var generation = 0
    private var guardTimer: Timer?
    private let queue = DispatchQueue(label: "com.clangerror.ClangNotch.levels", qos: .userInitiated)
    nonisolated static let log = Logger(subsystem: "com.clangerror.ClangNotch", category: "NowPlayingLevels")

    /// 전체 화면 앱 때문에 노치가 숨겨져 있고
    /// 미디어 드롭다운도 나와 있지 않으면 막대를 그릴 곳이 없다: 그동안은 탭도 FFT도 없다. 둘 중 하나가
    /// 돌아오면 탭을 다시 만들므로, 그 순간에는 막대가 저 혼자 움직일 수 있다.
    private var notchHidden = false
    private var cardDown = false
    private var playing: NowPlaying?

    private init() {}

    func setNotchHidden(_ hidden: Bool) {
        guard notchHidden != hidden else { return }
        notchHidden = hidden
        follow(playing)
    }

    func setCardDown(_ down: Bool) {
        guard cardDown != down else { return }
        cardDown = down
        follow(playing)
    }

    /// 재생 중인 것이 바뀔 때마다 호출된다.
    func follow(_ playing: NowPlaying?) {
        self.playing = playing
        guard let playing, playing.isPlaying, let pid = playing.pid,
              !notchHidden || cardDown,
              AppSettings.shared.enableNowPlaying, AppSettings.shared.enableNowPlayingLevels,
              !DemoMode.isActive, Self.isSafe else {
            stop()
            return
        }
        guard pid != self.pid else { return }
        stop()
        self.pid = pid
        generation += 1
        let mine = generation
        // 탭을 만들 때 오디오 캡처 권한 프롬프트를 기다릴 수 있다: 메인 스레드 밖에서.
        queue.async { [queue] in
            let made = LevelTap(pid: pid, queue: queue) { levels in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard NowPlayingLevels.shared.generation == mine else { return }
                        NowPlayingLevels.shared.bands.send(levels)
                    }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let levels = NowPlayingLevels.shared
                    guard levels.generation == mine, let made else {
                        if let made { queue.async { made.stop() } }
                        return
                    }
                    levels.tap = made
                    levels.startGuard()
                }
            }
        }
    }

    func stop() {
        generation += 1
        guardTimer?.invalidate()
        guardTimer = nil
        if let tap { queue.async { tap.stop() } }
        tap = nil
        pid = nil
        if bands.value != nil { bands.send(nil) }
    }

    /// 음악이 재생되는 중에 AirPods로 통화가 시작될 수 있다: 몇 초마다 다시 확인한다.
    private func startGuard() {
        guardTimer?.invalidate()
        guardTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard !NowPlayingLevels.isSafe else { return }
                NowPlayingLevels.log.info("Bluetooth output with the mic in use: levels off")
                NowPlayingLevels.shared.stop()
            }
        }
    }

    private static var isSafe: Bool {
        guard let output = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return true }
        let transport = AudioMixerManager.transportType(output)
        let bluetooth = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        return !bluetooth || AudioMixerManager.micCapturingAppName() == nil
    }
}

/// 탭 하나와 그 aggregate 기기, 읽기 전용.
final class LevelTap {
    private var tapID = AudioObjectID(0)
    private var aggID = AudioObjectID(0)
    private var procID: AudioDeviceIOProcID?

    init?(pid: pid_t, queue: DispatchQueue, onLevels: @escaping ([Float]) -> Void) {
        var process = AudioObjectID(0)
        var pidValue = pid
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                         UInt32(MemoryLayout<pid_t>.size), &pidValue, &size, &process) == noErr,
              process != 0 else {
            NowPlayingLevels.log.info("pid \(pid) plays no audio of its own")
            return nil
        }
        let description = CATapDescription(stereoMixdownOfProcesses: [process])
        description.name = "ClangNotchLevels"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr, let tapUID = AudioMixerManager.strProp(tapID, kAudioTapPropertyUID) else {
            NowPlayingLevels.log.error("tap not made (\(status)); audio capture may not be allowed")
            return nil
        }
        // 하위 기기 없음: 어디서도 재생하지 않고 탭만 읽는다.
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "ClangNotchLevelsAgg",
            kAudioAggregateDeviceUIDKey: "clangnotch.levels.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: 1]],
            kAudioAggregateDeviceTapAutoStartKey: 1,
        ]
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggID) == noErr else {
            AudioHardwareDestroyProcessTap(tapID)
            NowPlayingLevels.log.error("aggregate device not made")
            return nil
        }
        let analyzer = LevelAnalyzer(sampleRate: Self.sampleRate(of: aggID))
        var first = true
        let made = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, queue) { _, input, _, _, _ in
            if first { first = false; NowPlayingLevels.log.info("first audio from pid \(pid)") }
            if let levels = analyzer.push(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))) {
                onLevels(levels)
            }
        }
        guard made == noErr, procID != nil, AudioDeviceStart(aggID, procID) == noErr else {
            stop()
            NowPlayingLevels.log.error("levels didn't start")
            return nil
        }
        NowPlayingLevels.log.info("reading levels of pid \(pid)")
    }

    func stop() {
        if let procID {
            AudioDeviceStop(aggID, procID)
            AudioDeviceDestroyIOProcID(aggID, procID)
        }
        procID = nil
        if aggID != 0 { AudioHardwareDestroyAggregateDevice(aggID) }
        if tapID != 0 { AudioHardwareDestroyProcessTap(tapID) }
        aggID = 0
        tapID = 0
    }

    private static func sampleRate(of device: AudioObjectID) -> Double {
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr && rate > 0 ? rate : 48_000
    }
}

/// 모노 믹스의 1024포인트 FFT에서 얻은 여섯 대역, 각각 자신의 최근 평균에 견주어
/// 조용한 곡도 시끄러운 곡도 박자에 맞춰 막대가 움직이고, 빨리 오르고 빨리 내린다.
final class LevelAnalyzer {
    private static let log2n: vDSP_Length = 10
    private static let size = 1 << 10
    static let bandCount = 6
    private static let edges: [Double] = [60, 180, 500, 1_200, 3_000, 6_500, 14_000]

    private let setup: FFTSetup
    private let hop: Int
    private let bins: [Range<Int>]
    private var ring = [Float](repeating: 0, count: size)
    private var write = 0
    private var sinceLast = 0
    private var window = [Float](repeating: 0, count: size)
    private var frame = [Float](repeating: 0, count: size)
    private var real = [Float](repeating: 0, count: size / 2)
    private var imag = [Float](repeating: 0, count: size / 2)
    private var power = [Float](repeating: 0, count: size / 2)
    private var mono = [Float](repeating: 0, count: 4096)
    private var peaks = [Float](repeating: 1e-6, count: bandCount)
    private var shown = [Float](repeating: 0, count: bandCount)
    private var overallAverage: Float = 0

    init(sampleRate: Double) {
        setup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2))!
        hop = Int(sampleRate / 20)
        let binWidth = sampleRate / Double(Self.size)
        bins = (0..<Self.bandCount).map { band in
            let low = max(1, Int(Self.edges[band] / binWidth))
            let high = max(low + 1, min(Self.size / 2, Int(Self.edges[band + 1] / binWidth)))
            return low..<high
        }
        vDSP_hann_window(&window, vDSP_Length(Self.size), Int32(vDSP_HANN_NORM))
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// 새 오디오; 레벨은 50 ms마다 (초당 20회: 30회는 눈에 보이는 이득 없이 1% 더 들었다). 샘플별 작업은 vDSP가 한다: Swift 루프로
    /// 초당 96,000 샘플을 돌리면 디버그 빌드에서 코어의 몇 퍼센트를 썼다.
    func push(_ buffers: UnsafeMutableAudioBufferListPointer) -> [Float]? {
        guard let buffer = buffers.first, let data = buffer.mData else { return nil }
        let channels = max(1, Int(buffer.mNumberChannels))
        let frames = min(Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels, mono.count)
        guard frames > 0 else { return nil }
        let samples = data.bindMemory(to: Float.self, capacity: frames * channels)
        mono.withUnsafeMutableBufferPointer { out in
            let dest = out.baseAddress!
            if channels >= 2 {
                vDSP_vadd(samples, vDSP_Stride(channels), samples + 1, vDSP_Stride(channels), dest, 1, vDSP_Length(frames))
                var half: Float = 0.5
                vDSP_vsmul(dest, 1, &half, dest, 1, vDSP_Length(frames))
            } else {
                dest.update(from: samples, count: frames)
            }
            ring.withUnsafeMutableBufferPointer { ringPtr in
                var copied = 0
                while copied < frames {
                    let run = min(frames - copied, Self.size - write)
                    (ringPtr.baseAddress! + write).update(from: dest + copied, count: run)
                    write = (write + run) & (Self.size - 1)
                    copied += run
                }
            }
        }
        sinceLast += frames
        guard sinceLast >= hop else { return nil }
        sinceLast = 0
        return analyze()
    }

    private func analyze() -> [Float] {
        let n = Self.size
        // 오래된 것부터: `write`부터의 링, 그다음 그 시작.
        ring.withUnsafeBufferPointer { ringPtr in
            frame.withUnsafeMutableBufferPointer { framePtr in
                let tail = n - write
                framePtr.baseAddress!.update(from: ringPtr.baseAddress! + write, count: tail)
                (framePtr.baseAddress! + tail).update(from: ringPtr.baseAddress!, count: write)
            }
        }
        vDSP_vmul(frame, 1, window, 1, &frame, 1, vDSP_Length(n))
        real.withUnsafeMutableBufferPointer { realPtr in
            imag.withUnsafeMutableBufferPointer { imagPtr in
                var split = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
                frame.withUnsafeBufferPointer { framePtr in
                    framePtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(n / 2))
            }
        }
        var levels = [Float](repeating: 0, count: Self.bandCount)
        // 소리 전체의 박자도 더해 모든 막대가 킥에 올라오게 하고, 낮은 대역만 오르지 않게 한다.
        var overall: Float = 0
        power.withUnsafeBufferPointer { vDSP_meanv($0.baseAddress! + 1, 1, &overall, vDSP_Length(Self.size / 2 - 1)) }
        overallAverage = overallAverage <= 1e-9 ? overall : overallAverage + (overall - overallAverage) * 0.08
        let beat: Float = overall < 1e-8 ? 0 : min(1, max(0, 0.5 + log2(max(overall / max(overallAverage, 1e-9), 1e-3)) / 2.4))
        for band in 0..<Self.bandCount {
            let range = bins[band]
            var mean: Float = 0
            power.withUnsafeBufferPointer { vDSP_meanv($0.baseAddress! + range.lowerBound, 1, &mean, vDSP_Length(range.count)) }
            // 각 대역을 자신의 최근 1초쯤의 평균에 견주어 로그 스케일로 보며, 그중
            // 3분의 1은 소리 전체의 박자다: 박자가 막대를 튀어 오르게 하고, 그 뒤의 틈이
            // 내려앉히며, 유지되는 소리는 중간에 머문다. 최근 최대치에 견주면(이전 방식) 계속 큰 곡은
            // 막대가 거의 맨 위에서 조금만 움직였다 (사용자, 2026-11-12).
            // 합성 드럼 루프에서 유지되는 패드 대역은 이제 높이의 0.32만큼 움직이며, 이전에는 0.07이었다.
            peaks[band] = peaks[band] <= 1e-6 ? mean : peaks[band] + (mean - peaks[band]) * 0.08
            let ratio = mean / max(peaks[band], 1e-9)
            let own: Float = mean < 1e-8 ? 0 : min(1, max(0, 0.5 + log2(max(ratio, 1e-3)) / 2.4))
            let target = own * 0.65 + beat * 0.35
            let speed: Float = target > shown[band] ? 0.85 : 0.4
            shown[band] += (target - shown[band]) * speed
            levels[band] = shown[band]
        }
        return levels
    }
}
