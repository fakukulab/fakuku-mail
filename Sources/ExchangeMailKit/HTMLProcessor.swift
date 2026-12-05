import Foundation

/// 본문 HTML에서 꺼낸 data: 이미지 하나.
public struct ExtractedImage: Equatable, Sendable {
    public var filename: String
    public var mimeType: String
    public var data: Data
    /// nil이면 일반 첨부, 값이 있으면 `cid:`로 본문에 남는 인라인 이미지.
    public var contentID: String?

    public init(filename: String, mimeType: String, data: Data, contentID: String?) {
        self.filename = filename
        self.mimeType = mimeType
        self.data = data
        self.contentID = contentID
    }
}

public struct HTMLProcessResult: Sendable {
    public var html: String
    public var images: [ExtractedImage]
}

/// 보낼 본문 HTML을 다듬는다 (기획안 F1, F2).
/// - 서명(`data-signature`)과 인용문(`data-quote`) 안 이미지 → 인라인(cid) 유지
/// - 그 밖의 본문 이미지 → 일반 첨부로 빼고 `<img>`를 지운다 (설정으로 끌 수 있음)
public enum HTMLProcessor {

    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = [.caseInsensitive]) -> NSRegularExpression {
        // 패턴은 모두 이 파일의 상수라서 실패하지 않는다.
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static var imgRegex: NSRegularExpression {
        regex(#"<img\b[^>]*>"#, [.caseInsensitive, .dotMatchesLineSeparators])
    }
    private static var srcRegex: NSRegularExpression {
        regex(#"\bsrc\s*=\s*(?:"([^"]*)"|'([^']*)')"#)
    }
    private static var nameRegex: NSRegularExpression {
        regex(#"\b(?:data-filename|alt|title)\s*=\s*(?:"([^"]*)"|'([^']*)')"#)
    }
    private static var dataURIRegex: NSRegularExpression {
        regex(#"^data:([\w/+.-]+);base64,(.*)$"#, [.caseInsensitive, .dotMatchesLineSeparators])
    }

    /// 정규식의 첫 번째(또는 두 번째) 캡처 그룹 값.
    static func firstGroup(_ re: NSRegularExpression, in text: String) -> String? {
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        for i in 1..<m.numberOfRanges where m.range(at: i).location != NSNotFound {
            return ns.substring(with: m.range(at: i))
        }
        return nil
    }

    struct DataURI { var mimeType: String; var data: Data }

    static func decodeDataURI(_ src: String) -> DataURI? {
        let ns = src as NSString
        guard let m = dataURIRegex.firstMatch(in: src, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let mime = ns.substring(with: m.range(at: 1)).lowercased()
        let b64 = ns.substring(with: m.range(at: 2)).filter { !$0.isWhitespace }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return DataURI(mimeType: mime, data: data)
    }

    /// `<div ... data-signature ...> ... </div>` 같은 블록의 범위들 (중첩 div 고려).
    public static func blockRanges(in html: String, attribute: String) -> [Range<String.Index>] {
        let open = regex("<div\\b[^>]*\\b\(NSRegularExpression.escapedPattern(for: attribute))\\b[^>]*>")
        var ranges: [Range<String.Index>] = []
        var searchStart = html.startIndex
        while searchStart < html.endIndex,
              let m = open.firstMatch(in: html, range: NSRange(searchStart..<html.endIndex, in: html)),
              let openRange = Range(m.range, in: html) {
            var depth = 1
            var pos = openRange.upperBound
            var end = html.endIndex
            while depth > 0, pos < html.endIndex {
                let rest = pos..<html.endIndex
                guard let close = html.range(of: "</div", options: .caseInsensitive, range: rest) else { break }
                if let next = html.range(of: "<div", options: .caseInsensitive, range: rest),
                   next.lowerBound < close.lowerBound {
                    depth += 1
                    pos = next.upperBound
                } else {
                    depth -= 1
                    pos = html[close.upperBound...].firstIndex(of: ">").map { html.index(after: $0) } ?? html.endIndex
                    if depth == 0 { end = pos }
                }
            }
            ranges.append(openRange.lowerBound..<end)
            searchStart = end
        }
        return ranges
    }

    public static func signatureRanges(in html: String) -> [Range<String.Index>] {
        blockRanges(in: html, attribute: "data-signature")
    }

    /// 인라인으로 남겨야 하는 영역: 서명과 인용문.
    static func inlineRanges(in html: String) -> [Range<String.Index>] {
        signatureRanges(in: html) + blockRanges(in: html, attribute: "data-quote")
    }

    /// `blockRanges`와 같은 블록을 UTF-16 위치로 찾는다. 닫는 div까지 한 번에 훑어 본문이 수 MB여도 빠르다.
    private static func utf16BlockRanges(in ns: NSString, attribute: String) -> [NSRange] {
        let open = regex("<div\\b[^>]*\\b\(NSRegularExpression.escapedPattern(for: attribute))\\b[^>]*>")
        let tag = regex("<(/?)div\\b")
        var ranges: [NSRange] = []
        var searchStart = 0
        while searchStart < ns.length,
              let m = open.firstMatch(in: ns as String, range: NSRange(location: searchStart, length: ns.length - searchStart)) {
            var depth = 1
            var end = ns.length
            let from = NSMaxRange(m.range)
            tag.enumerateMatches(in: ns as String, range: NSRange(location: from, length: ns.length - from)) { t, _, stop in
                guard let t else { return }
                depth += t.range(at: 1).length > 0 ? -1 : 1
                if depth == 0 {
                    // 닫는 태그의 끝(>)까지
                    let close = ns.range(of: ">", range: NSRange(location: NSMaxRange(t.range), length: ns.length - NSMaxRange(t.range)))
                    end = close.location == NSNotFound ? ns.length : NSMaxRange(close)
                    stop.pointee = true
                }
            }
            ranges.append(NSRange(location: m.range.location, length: end - m.range.location))
            searchStart = max(end, NSMaxRange(m.range))
        }
        return ranges
    }

    /// 보정을 켜면 일반 첨부로 나갈 본문 이미지 수. 작성 창 안내 문구용이라 디코딩하지 않는다.
    public static func bodyImageCount(in html: String) -> Int {
        let ns = html as NSString
        // 그림 하나가 수 MB여도 느려지지 않게 태그나 주소를 복사하지 않고 위치만 본다 (글자를 칠 때마다 불린다).
        // 이 함수는 src가 data:로 시작하는지만 알면 된다 (그림을 해석하는 process와 다르다).
        // Swift 문자열 위치(String.Index) 변환은 본문이 크면 느리다: UTF-16 위치(NSRange)만 쓴다.
        let keepRanges = utf16BlockRanges(in: ns, attribute: "data-signature") + utf16BlockRanges(in: ns, attribute: "data-quote")
        return imgRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)).filter { m in
            guard let src = srcRegex.firstMatch(in: html, range: m.range) else { return false }
            let group = src.range(at: 1).location != NSNotFound ? src.range(at: 1) : src.range(at: 2)
            guard group.location != NSNotFound, group.length >= 5,
                  ns.substring(with: NSRange(location: group.location, length: 5)).lowercased() == "data:" else { return false }
            return !keepRanges.contains { NSLocationInRange(m.range.location, $0) }
        }.count
    }

    public static func process(html: String, convertBodyImagesToAttachments: Bool,
                               minInlineBytes: Int = 0) -> HTMLProcessResult {
        let keep = inlineRanges(in: html)
        let ns = html as NSString
        var out = ""
        var cursor = 0
        var images: [ExtractedImage] = []
        var counter = 0
        let runID = UUID().uuidString.prefix(8)

        for m in imgRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: m.range)
            guard let src = firstGroup(srcRegex, in: tag),
                  let uri = decodeDataURI(src),
                  let tagStart = Range(m.range, in: html)?.lowerBound else { continue }

            counter += 1
            let ext = fileExtension(for: uri.mimeType)
            var name = "image\(counter).\(ext)"
            if let given = firstGroup(nameRegex, in: tag).map(unescapeEntities), !given.isEmpty {
                name = given.contains(".") ? given : "\(given).\(ext)"
            }
            name = FilenameEncoder.normalize(name)

            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            cursor = NSMaxRange(m.range)

            let inKeptBlock = keep.contains { $0.contains(tagStart) }
            let keepInline = inKeptBlock || !convertBodyImagesToAttachments || uri.data.count < minInlineBytes
            if keepInline {
                let cid = "img\(counter).\(runID)@exchangemail"
                images.append(ExtractedImage(filename: name, mimeType: uri.mimeType, data: uri.data, contentID: cid))
                let tns = tag as NSString
                out += srcRegex.stringByReplacingMatches(in: tag, range: NSRange(location: 0, length: tns.length),
                                                         withTemplate: "src=\"cid:\(cid)\"")
            } else {
                // <img>는 지우고 첨부로 옮긴다.
                images.append(ExtractedImage(filename: name, mimeType: uri.mimeType, data: uri.data, contentID: nil))
            }
        }
        out += ns.substring(from: cursor)
        return HTMLProcessResult(html: out, images: images)
    }

    static func fileExtension(for mime: String) -> String {
        switch mime.lowercased() {
        case "image/jpeg", "image/jpg": "jpg"
        case "image/png": "png"
        case "image/gif": "gif"
        case "image/heic": "heic"
        case "image/webp": "webp"
        case "image/svg+xml": "svg"
        case "image/bmp": "bmp"
        case "image/tiff": "tiff"
        default: "bin"
        }
    }

    static func unescapeEntities(_ s: String) -> String {
        var r = s
        for (a, b) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            r = r.replacingOccurrences(of: a, with: b)
        }
        return r
    }

    public static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// 단순한 HTML → 평문 (text/plain 대체 본문용).
    public static func plainText(from html: String) -> String {
        var s = html
        for (pattern, replacement) in [(#"(?is)<(style|script|head)\b.*?</\1>"#, ""),
                                       (#"(?i)<br\s*/?>"#, "\n"),
                                       (#"(?i)</(p|div|li|tr|h[1-6]|blockquote)>"#, "\n"),
                                       (#"<[^>]+>"#, ""),
                                       (#"\n{3,}"#, "\n\n")] {
            s = s.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return unescapeEntities(s).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
