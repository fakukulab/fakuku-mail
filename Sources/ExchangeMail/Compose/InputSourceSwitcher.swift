import Carbon.HIToolbox
import Foundation

/// 키보드 입력 소스(한국어 2벌식, ABC, 일본어 …)를 언어로 찾아 바꾼다. 답장·전달할 때 원본 메일의 언어로 바로 입력하게 한다.
/// 시스템 설정 > 키보드에서 켜 둔 입력 소스 안에서만 고른다. 새로 켜거나 설정을 바꾸지 않는다.
///
/// 시스템의 `TISCopyInputSourceForLanguage`는 쓰지 않는다: 한국어를 물으면 선택할 수 없는 상위 항목
/// (`com.apple.inputmethod.Korean`)을 돌려주고, 실제로 고를 수 있는 항목은 그 아래 모드(`…Korean.2SetKorean`)다.
/// 그래서 켜 둔 입력 소스를 직접 훑어, 고를 수 있는 자판·입력 모드 중 이 언어를 쓰는 것을 찾는다.
enum InputSourceSwitcher {
    /// 켜 둔 입력 소스 중 지금 고를 수 있는 자판(키보드 레이아웃)과 입력 모드 (문자 팔레트 같은 것은 뺀다)
    static func selectableSources() -> [TISInputSource] {
        let filter = [kTISPropertyInputSourceIsEnabled as String: true] as CFDictionary
        let all = (TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource]) ?? []
        return all.filter { source in
            guard boolProperty(source, kTISPropertyInputSourceIsSelectCapable),
                  let type = stringProperty(source, kTISPropertyInputSourceType) else { return false }
            return type == (kTISTypeKeyboardLayout as String) || type == (kTISTypeKeyboardInputMode as String)
        }
    }

    /// 이 언어를 쓰는 입력 소스 (켜 둔 것 중). 없으면 nil. `language`는 "ko", "en", "zh-Hans" 같은 코드.
    /// 그 언어가 주 언어인 것을 먼저, 없으면 언어 목록에 들어 있는 것 (ABC는 영어 말고 프랑스어·독일어 같은 라틴 문자 언어도 쓴다).
    static func source(forLanguage language: String, in sources: [TISInputSource]? = nil) -> TISInputSource? {
        let sources = sources ?? selectableSources()
        for code in candidates(language) {
            if let s = sources.first(where: { languages(of: $0).first.map { matches($0, code) } ?? false }) { return s }
            if let s = sources.first(where: { languages(of: $0).contains { matches($0, code) } }) { return s }
        }
        return nil
    }

    /// 입력 소스 id (예: com.apple.inputmethod.Korean.2SetKorean)
    static func id(of source: TISInputSource) -> String? { stringProperty(source, kTISPropertyInputSourceID) }

    /// 입력 소스가 쓰는 언어들 (첫째가 주 언어)
    static func languages(of source: TISInputSource) -> [String] {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else { return [] }
        return (Unmanaged<CFArray>.fromOpaque(raw).takeUnretainedValue() as? [String]) ?? []
    }

    /// 지금 쓰는 입력 소스
    static func current() -> TISInputSource { TISCopyCurrentKeyboardInputSource().takeRetainedValue() }

    /// 입력 소스를 이 언어에 맞춘다. 지금 입력 소스가 이미 이 언어를 쓰면(한국어 입력 중인데 한국어 메일, 영어 자판으로
    /// 프랑스어 메일) 그대로 두고, 맞는 입력 소스를 켜 두지 않았으면 아무것도 하지 않는다. 바꿨으면 true.
    @discardableResult
    static func select(language: String) -> Bool {
        let now = current()
        if candidates(language).contains(where: { code in languages(of: now).contains { matches($0, code) } }) { return false }
        guard let target = source(forLanguage: language) else { return false }
        return TISSelectInputSource(target) == noErr
    }

    /// "zh-Hans"처럼 지역·문자 표기가 붙은 코드는 그대로 먼저, 안 되면 앞부분("zh")으로
    private static func candidates(_ language: String) -> [String] {
        let base = language.split(separator: "-").first.map(String.init) ?? language
        return base == language ? [language] : [language, base]
    }

    /// 입력 소스의 언어 코드가 찾는 코드와 같거나, 찾는 코드의 하위 표기다 ("zh"는 "zh-Hans"·"zh-Hant"도 맞는다)
    private static func matches(_ sourceLanguage: String, _ code: String) -> Bool {
        sourceLanguage == code || sourceLanguage.hasPrefix(code + "-")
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
