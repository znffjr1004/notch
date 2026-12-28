import Foundation

/// 양력 달의 짧은 이름, 앱의 언어로. 포매터의 이름은 Mac 의 언어를 따른다.
func shortMonthName(_ month: Int) -> String {
    var english = Calendar(identifier: .gregorian)
    english.locale = Locale(identifier: "en_US")
    return L("\(month)월", english.shortMonthSymbols[month - 1])
}
