import AppKit
import SwiftUI

/// 움직임의 길이와 곡선 (뷰에 숫자를 직접 쓰지 않는다). 모두 짧고 부드럽게: 빠른 반응이 먼저다.
/// 시스템 설정 > 손쉬운 사용 > 동작 줄이기를 켜면 움직임 없이 바로 바뀐다.
enum Motion {
    /// 작은 요소가 나타나고 사라질 때 (진행 막대, 안내 막대)
    static let quick = Animation.easeOut(duration: 0.15)
    /// 본문이 바뀔 때의 부드러운 전환
    static let fade = Animation.easeInOut(duration: 0.18)
    /// 본문 웹 보기가 나타나는 시간 (AppKit 애니메이션용, 초)
    static let fadeSeconds: TimeInterval = 0.18
    /// 줄이 목록에서 빠지거나 들어올 때, 접고 펼 때
    static let list = Animation.smooth(duration: 0.28)

    /// 동작 줄이기가 켜져 있는가
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

/// `withAnimation`과 같지만 동작 줄이기를 따른다.
@discardableResult
func withMotion<T>(_ animation: Animation = Motion.list, _ body: () throws -> T) rethrows -> T {
    try withAnimation(Motion.reduced ? nil : animation, body)
}

extension View {
    /// `animation(_:value:)`와 같지만 동작 줄이기를 따른다.
    func motion<V: Equatable>(_ animation: Animation = Motion.fade, value: V) -> some View {
        self.animation(Motion.reduced ? nil : animation, value: value)
    }
}
