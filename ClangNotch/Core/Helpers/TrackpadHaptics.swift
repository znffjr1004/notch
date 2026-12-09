import AppKit
import IOKit

/// ClangNotch 가 백그라운드에 있을 때도 닿는 트랙패드 탭. `NSHapticFeedbackManager` 는 최전면 앱에서만 울리는데 노치는
/// 결코 최전면이 아니므로, 비공개 MultitouchSupport 프레임워크로 트랙패드의 액추에이터를 직접 구동하고(HapticKey 처럼),
/// 그 프레임워크를 로드할 수 없으면 공개 API 로 되돌아간다.
@MainActor
enum TrackpadHaptics {
    private typealias CreateFn = @convention(c) (UInt64) -> UnsafeMutableRawPointer?
    private typealias OpenFn = @convention(c) (UnsafeMutableRawPointer) -> Int32
    private typealias ActuateFn = @convention(c) (UnsafeMutableRawPointer, Int32, UInt32, Float, Float) -> Int32

    private static let framework = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
    private static let create = symbol("MTActuatorCreateFromDeviceID", as: CreateFn.self)
    private static let open = symbol("MTActuatorOpen", as: OpenFn.self)
    private static let actuate = symbol("MTActuatorActuate", as: ActuateFn.self)
    private static var actuators: [(pointer: UnsafeMutableRawPointer, builtIn: Bool)] = []

    /// `strength` 1(가장 약함) … 8(가장 강함). 1–6 은 액추에이터 자체의 파형 ID 이고, 6 이 가장 세게 때리므로, 7 과 8 은
    /// 더 묵직하게 느껴지도록 6 을 40ms 간격으로 2번, 3번 반복한다. (ID 15 와 16 도 있지만 내장 트랙패드에서는 느낄 수 없다.)
    static func tap(strength: Int) {
        let level = min(max(strength, 1), 8)
        pulse(id: Int32(min(level, 6)))
        for extra in 0..<max(level - 6, 0) {
            Task {
                try? await Task.sleep(for: .milliseconds(40 * (extra + 1)))
                pulse(id: 6)
            }
        }
    }

    private static func pulse(id: Int32) {
        if actuators.isEmpty { actuators = openActuators() }
        // 덮개를 닫음(클램셸): 내장 트랙패드는 그 밑에 있으므로 가만히 있고, Magic Trackpad 는 여전히 탭을 받는다
        // (사용자, 2026-11-11). 공개 폴백은 둘을 구분하지 못한다.
        let lidClosed = Self.lidClosed
        guard let actuate, !actuators.isEmpty else {
            if !lidClosed { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
            return
        }
        let targets = actuators.filter { !(lidClosed && $0.builtIn) }
        guard !targets.isEmpty else { return }
        // 사라진 트랙패드(Magic Trackpad 꺼짐)는 실패한다. 다음에 다시 찾는다.
        if !targets.contains(where: { actuate($0.pointer, id, 0, 0, 2) == 0 }) {
            actuators = []
        }
    }

    /// IOPMrootDomain 의 AppleClamshellState: MacBook 덮개가 닫혀 있다.
    private static var lidClosed: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, nil, 0)?
            .takeRetainedValue() as? Bool ?? false
    }

    /// 모든 멀티터치 장치의 액추에이터: 내장 트랙패드("MT Built-In")와 모든 Magic Trackpad.
    private static func openActuators() -> [(pointer: UnsafeMutableRawPointer, builtIn: Bool)] {
        guard let create, let open else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [(pointer: UnsafeMutableRawPointer, builtIn: Bool)] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let id = IORegistryEntryCreateCFProperty(service, "Multitouch ID" as CFString, nil, 0)?
                    .takeRetainedValue() as? UInt64,
                  let actuator = create(id), open(actuator) == 0 else { continue }
            let builtIn = IORegistryEntryCreateCFProperty(service, "MT Built-In" as CFString, nil, 0)?
                .takeRetainedValue() as? Bool ?? false
            result.append((actuator, builtIn))
        }
        return result
    }

    private static func symbol<T>(_ name: String, as: T.Type) -> T? {
        guard let framework, let pointer = dlsym(framework, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
}
