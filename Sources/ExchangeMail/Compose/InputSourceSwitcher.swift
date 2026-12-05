import Carbon.HIToolbox
import Foundation

/// 키보드 입력 소스(한국어 2벌식, ABC, 일본어 …)를 언어로 찾아 바꾼다. 답장·전달할 때 원본 메일의 언어로 바로 입력하게 한다.
/// 시스템 설정 > 키보드에서 켜 둔 입력 소스 안에서만 고른다. 새로 켜거나 설정을 바꾸지 않는다.
enum InputSourceSwitcher {
    /// 이 언어를 쓰는 입력 소스 (켜 둔 것 중). 없으면 nil. `language`는 "ko", "en", "zh-Hans" 같은 코드.
    static func source(forLanguage language: String) -> TISInputSource? {
        for code in candidates(language) {
            guard let source = TISCopyInputSourceForLanguage(code as CFString)?.takeRetainedValue(),
                  boolProperty(source, kTISPropertyInputSourceIsSelectCapable) else { continue }
            return source
        }
        return nil
    }

    /// 입력 소스 id (예: com.apple.inputmethod.Korean.2SetKorean)
    static func id(of source: TISInputSource) -> String? { stringProperty(source, kTISPropertyInputSourceID) }

    /// 지금 쓰는 입력 소스 id
    static func currentID() -> String? {
        id(of: TISCopyCurrentKeyboardInputSource().takeRetainedValue())
    }

    /// 입력 소스를 이 언어에 맞춘다. 이미 맞으면 그대로 두고, 맞는 입력 소스를 켜 두지 않았으면 아무것도 하지 않는다.
    /// 바꿨으면 true.
    @discardableResult
    static func select(language: String) -> Bool {
        guard let source = source(forLanguage: language), let target = id(of: source), target != currentID() else { return false }
        return TISSelectInputSource(source) == noErr
    }

    /// "zh-Hans"처럼 지역·문자 표기가 붙은 코드는 그대로 먼저, 안 되면 앞부분("zh")으로
    private static func candidates(_ language: String) -> [String] {
        let base = language.split(separator: "-").first.map(String.init) ?? language
        return base == language ? [language] : [language, base]
    }

    private static func stringProperty(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let raw = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    private static func boolProperty(_ source: TISInputSource, _ key: CFString) -> Bool {
        guard let raw = TISGetInputSourceProperty(source, key) else { return false }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(raw).takeUnretainedValue())
    }
}
