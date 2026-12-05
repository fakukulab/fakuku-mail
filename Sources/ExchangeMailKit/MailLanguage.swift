import Foundation
import NaturalLanguage

/// 받은 메일이 어느 언어로 쓰였는지 알아낸다. 답장·전달할 때 키보드 입력 소스를 그 언어로 맞추는 데 쓴다.
public enum MailLanguage {
    /// 언어를 판단할 글자 수 (본문 앞부분이면 충분하고, 오래 걸리지 않게)
    static let sampleLength = 2000
    /// HTML에서 글자를 뽑기 전에 자르는 길이 (그림이 data: 주소로 들어 있는 수 MB 본문을 훑지 않게)
    static let htmlLimit = 60_000
    /// 이 확률 이상일 때만 믿는다. 짧거나 여러 언어가 섞여 애매하면 바꾸지 않는 편이 낫다.
    static let minimumConfidence = 0.55

    /// 메일의 언어 코드 ("ko", "en", "ja", "zh-Hans", "zh-Hant", "fr" …). 확실하지 않으면 nil.
    /// 제목과 본문 앞부분을 본다. 주소·링크는 뺀다 (영어로 보이게 하므로).
    public static func detect(subject: String?, bodyHTML: String) -> String? {
        detect(text: sample(subject: subject, bodyHTML: bodyHTML))
    }

    public static func detect(text: String) -> String? {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letters >= 4 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              language != .undetermined, confidence >= minimumConfidence else { return nil }
        return language.rawValue
    }

    /// 판단에 쓸 글: 제목 + 본문 앞부분(HTML 태그, 링크, 이메일 주소 뺀)
    static func sample(subject: String?, bodyHTML: String) -> String {
        var html = String(bodyHTML.prefix(htmlLimit))
        // 잘린 태그 조각이 글로 남지 않게
        if let open = html.lastIndex(of: "<"), !html[open...].contains(">") { html = String(html[..<open]) }
        var text = HTMLProcessor.plainText(from: html)
        for pattern in [#"https?://\S+"#, #"\b[\w.+-]+@[\w-]+(\.[\w-]+)+\b"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        let body = String(text.prefix(sampleLength))
        let head = (subject ?? "").replacingOccurrences(of: #"^((re|fw|fwd|회신|전달)\s*:\s*)+"#, with: "",
                                                        options: [.regularExpression, .caseInsensitive])
        return head.isEmpty ? body : head + "\n" + body
    }
}
