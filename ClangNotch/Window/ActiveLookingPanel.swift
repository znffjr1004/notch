import AppKit

/// Liquid Glass는 key이자 활성으로 보이는 창에서만 맑고 렌즈 같은 모습을 그리고,
/// 그 외에서는 흐린 블러로 돌아간다. BetterDisplay의 OSDPanel처럼 외관 검사
/// (그중 둘은 비공개 AppKit 셀렉터)에 key가 되지 않고 답해서 입력은 있던 곳에
/// 그대로 남는다. AppKit이 이름을 바꾸면 유리가 다시 흐려질 뿐이다.
class ActiveLookingPanel: NSPanel {
    @objc(_hasActiveAppearance) private func hasActiveAppearancePrivate() -> Bool { true }
    @objc(_hasKeyAppearance) private func hasKeyAppearancePrivate() -> Bool { true }
    @objc(hasKeyAppearance) private func appearsKey() -> Bool { true }
}
