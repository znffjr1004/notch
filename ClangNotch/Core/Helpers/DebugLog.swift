import Foundation

/// 디버그 전용 로깅 함수 - 운영에서 CPU 를 아끼려고 DEBUG 빌드에서만 출력한다
@inline(__always)
func debugLog(_ message: @autoclosure () -> String) {
    #if DEBUG
    print(message())
    #endif
}
