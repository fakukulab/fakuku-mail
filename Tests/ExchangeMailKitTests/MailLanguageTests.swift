import Foundation
import Testing
@testable import ExchangeMailKit

@Test("본문의 언어를 알아낸다: 한국어, 영어, 일본어, 중국어")
func detectLanguages() {
    #expect(MailLanguage.detect(subject: nil, bodyHTML: "<p>안녕하세요, 지난주에 보내 드린 견적서를 검토해 주시기 바랍니다.</p>") == "ko")
    #expect(MailLanguage.detect(subject: nil, bodyHTML: "<div>Hello, please review the attached quotation and let us know by Friday.</div>") == "en")
    #expect(MailLanguage.detect(subject: nil, bodyHTML: "<p>お世話になっております。添付の見積書をご確認いただけますでしょうか。</p>") == "ja")
    #expect(MailLanguage.detect(subject: nil, bodyHTML: "<p>您好，请查收附件中的报价单，并在周五之前回复我们。</p>") == "zh-Hans")
}

@Test("영어 단어가 섞인 한국어 메일은 한국어, 제목은 판단을 돕는다")
func detectMixedAndSubject() {
    #expect(MailLanguage.detect(subject: "RE: 3분기 견적", bodyHTML: "<p>Booth 면적은 24sqm이고 invoice는 다음 주에 발행됩니다. 확인 부탁드립니다.</p>") == "ko")
    #expect(MailLanguage.detect(subject: "견적서 송부드립니다", bodyHTML: "<p>OK</p>") == "ko")
}

@Test("애매하거나 글이 거의 없으면 알아내지 않는다")
func detectUnsure() {
    #expect(MailLanguage.detect(subject: nil, bodyHTML: "<p>   </p>") == nil)
    #expect(MailLanguage.detect(subject: nil, bodyHTML: "<p>123 456 789</p>") == nil)
    #expect(MailLanguage.detect(subject: nil, bodyHTML: "<p>https://example.com/a/b?c=1 info@example.com</p>") == nil)
}

@Test("주소와 링크는 영어로 보이게 하지 않는다")
func detectIgnoresLinks() {
    let html = "<p>안녕하세요. 자료는 https://example.com/documents/quarterly-report-final-version 에서 받으세요. 문의는 sales@example.com 으로 주세요.</p>"
    #expect(MailLanguage.detect(subject: nil, bodyHTML: html) == "ko")
}

@Test("수 MB 그림이 든 본문에서도 빠르고, 그림 데이터가 글로 읽히지 않는다")
func detectWithBigImages() {
    let big = Data(count: 1_500_000).base64EncodedString()
    let html = "<p>안녕하세요. 사진을 보내 드립니다. 확인해 주세요.</p><img src=\"data:image/png;base64,\(big)\"><p>감사합니다.</p>"
    let start = Date()
    let language = MailLanguage.detect(subject: nil, bodyHTML: html)
    #expect(language == "ko")
    #expect(Date().timeIntervalSince(start) < 0.2)
}

@Test("답장·전달 초안에 원본 메일의 언어가 들어가고, 새 메시지에는 없다")
func draftCarriesLanguage() {
    let m = MailMessage(id: "m1", subject: "견적서", from: Recipient(name: "김", address: "k@example.com"),
                        receivedDateTime: Date(), bodyPreview: nil)
    let body = "<p>안녕하세요. 견적서를 보내 드립니다. 검토 후 회신 부탁드립니다.</p>"
    #expect(ReplyBuilder.draft(kind: .reply, message: m, bodyHTML: body, myAddress: "me@example.com").inputLanguage == "ko")
    #expect(ReplyBuilder.draft(kind: .forward, message: m, bodyHTML: body, myAddress: "me@example.com").inputLanguage == "ko")
    #expect(ComposeDraft().inputLanguage == nil)
}
