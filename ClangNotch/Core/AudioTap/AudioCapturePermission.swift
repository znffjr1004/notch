import Foundation

/// macOS가 이 앱의 다른 앱 소리 캡처(앱별 볼륨 믹서, 음파 막대)를 허용하는지.
/// 탭을 만들지 않고 물어볼 공개 방법이 없고 탭은 프롬프트를 띄울 수 있으므로, TCC의
/// preflight를 그대로 읽는다, 다른 오디오 탭 앱처럼. 그 호출이 없으면 허용되지 않은 것으로 센다:
/// 그러면 설정에 "오디오 캡처 권한 필요" 안내가 남으며, 이 함수가 결정하는 것은 그것뿐이다.
enum AudioCapturePermission {
    static var isGranted: Bool {
        guard let preflight else { return false }
        return preflight("kTCCServiceAudioCapture" as CFString, nil) == 0
    }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private static let preflight: Preflight? = {
        guard let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW),
              let symbol = dlsym(tcc, "TCCAccessPreflight") else { return nil }
        return unsafeBitCast(symbol, to: Preflight.self)
    }()
}
