import AppKit
import ExchangeMailKit
import Foundation
import Sparkle

/// Self-test for agents: runs the app's real functions on the demo mailbox and a /tmp store,
/// prints PASS or FAIL per check, and quits with exit code 0 or 1.
///   APP_STORE=/tmp/FAKUKUMail-self ~/Applications/FAKUKU\ Mail.app/Contents/MacOS/FAKUKUMail --selftest
/// (tools/selftest.sh does this.) Add a check for every story with logic.
enum SelfTest {
    static var requested: Bool { CommandLine.arguments.contains("--selftest") }
    /// Read by AppDelegate.applicationWillTerminate.
    static var exitCode: Int32 = 0
    private static var failures = 0
    private static var count = 0

    /// 마지막으로 끝난 검사 (멈추면 어디서 멈췄는지 알린다)
    private static var lastCheck = "(아직 없음)"  // l10n: data

    /// 앱이 뜨자마자: 시작을 알리고, 4분 안에 끝나지 않으면 마지막 검사 이름을 찍고 끝낸다 (터미널이 하염없이 기다리지 않게)
    static func started() {
        setvbuf(stdout, nil, _IOLBF, 0)
        print("SELFTEST start (메인 창을 기다립니다)")  // l10n: data
        DispatchQueue.main.asyncAfter(deadline: .now() + 240) {
            print("SELFTEST TIMEOUT: 4분 안에 끝나지 않았습니다. 마지막으로 끝난 검사: \(lastCheck), 검사 \(count)개")  // l10n: data
            exit(2)
        }
    }

    static func runIfRequested(model: AppModel) {
        guard requested else { return }
        print("SELFTEST 메인 창이 떴습니다")  // l10n: data
        // Print each line at once, so a crash keeps the lines before it.
        setvbuf(stdout, nil, _IOLBF, 0)
        guard Store.isDemo, let demo = model.demoService else {
            print("SELFTEST refused: set APP_STORE to a folder in /tmp")
            finish(code: 1)
            return
        }
        /// 선택을 바꾸면 didSet이 본문을 불러온다. 직접 부르지 않고 끝나기를 기다린다 (데모 서비스는 바로 답한다).
        @MainActor func open(_ id: String) async {
            model.selectedMessageID = id
            try? await Task.sleep(for: .seconds(0.4))
        }
        Task {
            try? await Task.sleep(for: .seconds(1))
            await model.reloadAll()
            try? await Task.sleep(for: .seconds(0.3))

            // S-002
            check("S-002 시작하면 받은 편지함이 선택된다", model.selectedFolderID == "inbox")
            check("S-002 폴더는 잘 알려진 순서다", model.folders.prefix(3).map(\.id) == ["inbox", "drafts", "sentitems"])

            // S-003, S-004
            check("S-003 받은 편지함에 메일이 있다", !model.messages.isEmpty)
            let unreadBefore = model.selectedFolder?.unreadItemCount ?? 0
            await open("m1")
            check("S-004 메일을 열면 본문이 보인다", model.detail?.id == "m1" && model.detailBody != nil)
            check("S-004 cid 그림이 data URI로 바뀐다",
                  model.detailBody?.content.contains("data:image/svg+xml;base64,") == true
                      && model.detailBody?.content.contains("cid:") == false)
            check("S-004 안 읽은 메일을 열면 읽음이 된다",
                  model.messages.first { $0.id == "m1" }?.isRead == true
                      && (model.selectedFolder?.unreadItemCount ?? 0) == unreadBefore - 1)
            // 사이드바 숫자와 Dock 배지가 보는 계정별 폴더도 바로 줄어든다 (다음 새로 고침을 기다리지 않는다)
            let sidebarInbox = model.accountFolders.values.flatMap { $0 }.first { $0.kind == "inbox" }?.unreadItemCount
            check("읽으면 사이드바·Dock의 읽지 않은 수도 바로 준다",
                  sidebarInbox == model.selectedFolder?.unreadItemCount,
                  "sidebar=\(sidebarInbox.map(String.init) ?? "nil") list=\((model.selectedFolder?.unreadItemCount).map(String.init) ?? "nil")")
            check("S-005 인라인 그림은 첨부 목록에 없다",
                  model.listedAttachments.map(\.name) == ["2024년 3분기 장비 견적서.pdf"])

            // S-016
            await open("m3")
            check("S-016 원격 이미지가 있으면 차단 막대가 뜬다", model.detailHasRemoteContent && !model.remoteContentAllowed)
            model.allowRemoteContentForSelection()
            check("S-016 불러오기를 누르면 허용된다", model.remoteContentAllowed)
            await open("m2")
            check("S-016 다른 메일로 옮기면 다시 차단된다", !model.remoteContentAllowed)

            // S-047 메일 활동 보호 (테스트 저장소라 설정은 저장하지 않는다)
            await open("m3")
            model.protectMailActivity = true
            check("S-047 메일 활동 보호가 켜져 있으면 원격 그림을 앱이 대신 받는다", model.detailRemote == .proxied)
            let shielded = model.protectedPage(id: "m3", body: model.detailBody, remote: .proxied)
            check("S-047 추적 픽셀은 빼고 나머지 그림은 대신 받는 주소로",
                  shielded.blockedTrackers == 1 && shielded.html.contains("\(TrackingProtection.scheme)://image?u=")
                      && !shielded.html.contains("wf/open") && !shielded.html.contains("src=\"https://news.example.com/banner.png"))
            check("S-047 대신 받는 주소만 허용하는 보안 정책",
                  shielded.html.contains("img-src data: \(TrackingProtection.scheme):"))
            model.protectMailActivity = false
            model.blockAllRemote = true
            check("S-047 보호를 끄고 모든 원격 콘텐츠 차단을 켜면 막는다", model.detailRemote == .blocked)
            model.blockAllRemote = false
            check("S-047 둘 다 끄면 원래 서버에서 불러온다", model.detailRemote == .allowed)
            model.protectMailActivity = true
            model.blockAllRemote = true
            var junkMail = MailMessage(id: "junk-test", subject: "x", from: nil, receivedDateTime: Date())
            junkMail.parentFolderId = "junkemail"
            check("S-047 정크 메일의 원격 그림은 보호를 켜도 막는다", model.remoteMode(for: junkMail, allowed: false) == .blocked)
            check("S-047 불러오기를 누른 메일은 그대로 불러온다", model.remoteMode(for: junkMail, allowed: true) == .allowed)

            // S-048 맥 Mail 같은 설정 탭
            check("S-048 설정 탭이 맥 Mail 순서로 나뉜다",
                  SettingsTab.allCases.map(\.title) == ["일반", "계정", "정크 메일", "서체 및 색상", "보기", "작성", "서명", "규칙", "자동 응답", "알림"])

            // S-013
            // 열면 읽음이 되므로, 한 번 바꾸면 읽지 않음, 다시 바꾸면 읽음.
            let unreadOpen = model.selectedFolder?.unreadItemCount ?? 0
            await model.toggleReadSelected()
            check("S-013 읽지 않음으로 바꿀 수 있다", model.selectedMessage?.isUnread == true
                  && (model.selectedFolder?.unreadItemCount ?? 0) == unreadOpen + 1)
            await model.toggleReadSelected()
            check("S-013 다시 바꾸면 읽음", model.selectedMessage?.isRead == true
                  && (model.selectedFolder?.unreadItemCount ?? 0) == unreadOpen)

            // S-041 필터, S-042 정렬 (받은 편지함이 처음 상태일 때)
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.4))
            let unfilteredCount = model.messages.count
            await model.setRead(id: "m2", false)   // 앞 테스트가 모두 읽음으로 바꿨다
            model.listFilter.unread = true
            await model.loadMessages(keepSelection: true)
            check("S-041 읽지 않음 필터는 안 읽은 메일만",
                  model.messages.map(\.id).contains("m2") && model.messages.allSatisfy(\.isUnread))
            await model.setRead(id: "m2", true)
            model.listFilter = MailFilter()
            model.listFilter.highImportance = true
            await model.loadMessages(keepSelection: true)
            check("S-041 높은 우선순위 필터", model.messages.map(\.id) == ["m2"])
            model.listFilter = MailFilter()
            model.listFilter.category = "빨강 범주"
            await model.loadMessages(keepSelection: true)
            check("S-041 범주 필터", model.messages.map(\.id) == ["m2"] && model.categories.contains("빨강 범주"))
            model.listFilter = MailFilter()
            await model.loadMessages(keepSelection: true)
            check("S-041 모든 필터 해제하면 원래 목록", model.messages.count == unfilteredCount)

            model.listSort = MailSort(key: .sender, descending: false)
            let senders = model.messages.map { $0.from?.emailAddress.display ?? "" }
            check("S-042 보낸 사람 오름차순",
                  zip(senders, senders.dropFirst()).allSatisfy { $0.localizedStandardCompare($1) != .orderedDescending })
            model.listSort = MailSort(key: .date, descending: false)
            await model.loadMessages(keepSelection: true)
            let dates = model.messages.compactMap(\.receivedDateTime)
            check("S-042 오래된 항목 우선", dates == dates.sorted())
            model.listSort = MailSort()
            await model.loadMessages(keepSelection: true)

            // S-032: 첨부 미리보기 파일
            await open("m1")
            if let pdf = model.listedAttachments.first {
                let url = model.previewFile(for: pdf)
                let written = url.flatMap { try? Data(contentsOf: $0) }
                check("S-032 첨부를 NFC 이름의 임시 파일로 써서 훑어본다",
                      url?.lastPathComponent == "2024년 3분기 장비 견적서.pdf" && written == pdf.data)
                await model.preview(pdf)
                check("S-032 훑어보기를 누르면 Quick Look 주소가 정해진다", model.previewURL == url)
                model.previewURL = nil
                // 내용이 빠진 첨부는 서버에서 받아 온다 (큰 파일, 첨부된 메일)
                var stripped = pdf
                stripped.contentBytes = nil
                let fetched = await model.loadedAttachment(stripped, messageID: "m1")
                check("첨부 내용이 빠져 있으면 서버에서 받아 저장·열기를 할 수 있다", fetched?.data == pdf.data)
                await model.preview(FileAttachment(id: "x", name: "없음.pdf", contentType: nil, size: 10, isInline: false, contentBytes: nil))
                check("S-032 내용이 없는 첨부는 열지 않고 이유를 알린다", model.previewURL == nil && model.errorMessage != nil)
                model.errorMessage = nil
            }

            // S-033: 모든 폴더 검색
            model.searchScope = .all
            model.searchText = "견적"
            await model.loadMessages()
            let everywhere = model.messages.map(\.id)
            check("S-033 모든 폴더 검색은 다른 폴더의 메일도 찾는다", everywhere.contains("s2") && everywhere.contains("m1"))
            check("S-033 다른 폴더의 결과에는 폴더 꼬리표가 붙는다",
                  model.messages.first { $0.id == "s2" }.flatMap { model.folderTag(for: $0) } == "보낸 편지함")
            model.searchScope = .folder
            await model.loadMessages()
            check("S-033 이 폴더 검색은 이 폴더만", !model.messages.contains { $0.id == "s2" })
            model.searchText = ""
            await model.loadMessages()

            // S-025: 대화별로 묶어 보기 (설정을 잠깐 켜고 끝에서 되돌린다)
            let defaults = UserDefaults.standard
            let savedThreaded = defaults.object(forKey: "list.threaded")
            defaults.set(true, forKey: "list.threaded")
            await model.loadRelated(for: "inbox", searching: false)
            let quote = model.conversations.first { $0.id == "conv-quote" }
            check("S-025 견적 대화는 목록에서 한 줄(이 폴더 2통)이다", quote?.messages.count == 2 && quote?.latest.id == "m1")
            check("대화 수에는 보낸 편지함의 내 답장도 센다 (어느 폴더에서나 같은 모양)", quote?.count == 3)
            await model.setRead(id: "m7", false)
            await open("m2")
            await open("m1")
            check("S-025 대화를 열면 보낸 메일까지 3통이 오래된 순으로", model.thread.map(\.id) == ["s2", "m7", "m1"])
            check("S-025 다른 폴더의 메일에는 폴더 꼬리표", model.thread.first.flatMap { model.folderTag(for: $0) } == "보낸 편지함")
            check("S-025 대화를 열면 이 폴더의 그 대화가 모두 읽음", model.messages.first { $0.id == "m7" }?.isRead == true)
            model.showInThread("m7")
            try? await Task.sleep(for: .seconds(0.4))
            check("S-025 대화 안의 메일을 누르면 그 메일이 열린다", model.detail?.id == "m7" && model.selectedMessageID == "m1")
            check("S-025 답장은 펼친 메일에 대한 답장이다", model.draft(.reply)?.subject == "RE: [견적] 3분기 장비 견적 요청")
            model.showInThread("m1")
            try? await Task.sleep(for: .seconds(0.4))
            defaults.set(false, forKey: "list.threaded")
            check("S-025 대화별로 정리를 끄면 한 통씩 오간다", model.navigationOrder.contains("m7"))
            defaults.set(true, forKey: "list.threaded")
            check("S-025 대화별이면 대화 안 예전 메일로는 가지 않는다", !model.navigationOrder.contains("m7"))

            // S-007
            await open("m1")
            let reply = model.draft(.replyAll)
            check("S-007 전체 답장 제목", reply?.subject == "RE: [견적] 3분기 장비 견적서 송부드립니다")
            check("S-007 전체 답장 받는 사람과 참조", reply?.to.contains("minji.kim@fabrikam.com") == true
                  && reply?.cc.contains("seojun.park@fabrikam.com") == true
                  && reply?.cc.contains(DemoMailService.myAddress) == false)
            check("S-007 답장은 스레드 헤더를 갖는다", reply?.inReplyTo == "<m1@fabrikam.com>")
            check("S-007 인용문의 그림은 data URI다", reply?.quoteHTML.contains("data:image/svg+xml") == true)
            let forward = model.draft(.forward)
            check("S-007 전달은 원본 첨부를 가져온다", forward?.forwardAttachmentsFrom == "m1")
            // S-084: 전체 답장만 보내기 전에 묻는다
            if let reply {
                let replyAllCompose = ComposeModel(draft: reply)
                await replyAllCompose.setUp(app: model, fixDefault: true)
                check("S-084 전체 답장은 보내기 전에 묻는다", replyAllCompose.needsReplyAllConfirmation
                      && replyAllCompose.allRecipients.count >= 2, "\(replyAllCompose.allRecipients)")
            }
            // 1.0.9: 전체 답장이라도 받는 사람·참조·숨은 참조를 합쳐 한 명이면 묻지 않는다 (같은 주소는 한 명)
            if let reply {
                let single = ComposeModel(draft: reply)
                single.to = "minji.kim@fabrikam.com"; single.cc = "김민지 <Minji.Kim@fabrikam.com>"; single.bcc = ""
                let two = ComposeModel(draft: reply)
                two.to = "minji.kim@fabrikam.com"; two.cc = ""; two.bcc = "seojun.park@fabrikam.com"
                check("1.0.9 전체 답장이라도 받는 사람이 모두 한 명이면 묻지 않는다",
                      !single.needsReplyAllConfirmation && two.needsReplyAllConfirmation, "\(single.allRecipients) \(two.allRecipients)")
            }
            // S-090: 목록의 답장함·전달함 표시
            check("S-090 답장·전달 창은 원본 메일 id를 갖는다",
                  reply?.originalMessageID == "m1" && forward?.originalMessageID == "m1")
            let inboxPage = try? await model.service.messages(folderID: "inbox", search: nil)
            let stateOf = { (id: String) in inboxPage?.messages.first { $0.id == id }?.replyState }
            check("S-090 목록이 답장함·전달함 표시를 받는다", stateOf("m3") == .replied && stateOf("m4") == .forwarded
                  && stateOf("m2") == nil, "\(String(describing: stateOf("m3"))) \(String(describing: stateOf("m4")))")
            await model.noteReplyState(id: "m5", state: .repliedAll)
            let m5 = try? await model.service.message(id: "m5")
            check("S-090 보낸 뒤 원본에 전체 답장함 표시를 남긴다", m5?.replyState == .repliedAll)
            check("S-090 작성 창 종류에서 표시를 고른다", ReplyState(.reply) == .replied && ReplyState(.forward) == .forwarded
                  && ReplyState(ComposeKind.new) == nil)
            check("S-084 답장·전달·새 메시지는 묻지 않는다",
                  [model.draft(.reply), forward, ComposeDraft()].allSatisfy { d in
                      d.map { !ComposeModel(draft: $0).needsReplyAllConfirmation } == true })

            // S-006, S-008, S-010: 작성 창이 쓰는 그대로 MIME을 만들고 보낸다
            let signature = model.signatures.defaultSignature(kind: .reply, account: model.auth.email)
            check("S-010 답장 기본 서명이 있다", signature?.name == "간단 서명")
            if let reply {
                let photo = "<img src=\"data:image/png;base64,\(Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString())\" alt=\"현장사진.png\">"
                let full = model.signatures.signatures.first { $0.name == "회사 서명" }
                let body = "<div>안녕하세요\(photo)</div>" + SignatureComposer.block(for: full) + reply.quoteHTML
                let nfdFile = FileManager.default.temporaryDirectory
                    .appending(path: "견적서_최종.pdf".decomposedStringWithCanonicalMapping)
                try? Data("pdf".utf8).write(to: nfdFile)
                let input = ComposeSender.Input(from: MailAddress(name: "데모 사용자", address: DemoMailService.myAddress),
                                                to: reply.to, cc: reply.cc, bcc: "", subject: reply.subject,
                                                bodyHTML: body, font: .current, files: [nfdFile], extraAttachments: [],
                                                draft: reply, fixEnabled: true)
                do {
                    let mime = try ComposeSender.build(input, options: FixOptions())
                    let text = String(decoding: mime, as: UTF8.self)
                    check("S-006 본문 그림은 일반 첨부로 나간다", text.contains("filename*=UTF-8''%ED%98%84%EC%9E%A5%EC%82%AC%EC%A7%84.png"))
                    check("S-006 서명 그림은 인라인으로 남는다", text.contains("multipart/related") && text.contains("Content-ID: <"))
                    check("S-006 NFD 파일명이 NFC로 나간다",
                          text.contains(FilenameEncoder.rfc2231Parameter(key: "filename", filename: "견적서_최종.pdf")))
                    check("S-007 답장 MIME에 In-Reply-To가 있다", text.contains("In-Reply-To: <m1@fabrikam.com>"))
                    let sentBefore = demo.sent.count
                    try await model.service.sendMIME(mime)
                    check("S-006 보내면 서비스에 MIME이 전달된다", demo.sent.count == sentBefore + 1)

                    let off = try ComposeSender.build(ComposeSender.Input(
                        from: input.from, to: input.to, cc: "", bcc: "", subject: "x", bodyHTML: "<div>\(photo)</div>", font: .current,
                        files: [], extraAttachments: [], draft: ComposeDraft(), fixEnabled: false), options: FixOptions())
                    let offText = String(decoding: off, as: UTF8.self)
                    check("S-008 보정을 끄면 본문 그림은 인라인", offText.contains("multipart/related") && !offText.contains("Content-Disposition: attachment"))
                } catch {
                    check("S-006 MIME 만들기", false, error.localizedDescription)
                }
                do {
                    _ = try ComposeSender.build(ComposeSender.Input(
                        from: input.from, to: "잘못된 주소", cc: "", bcc: "", subject: "x", bodyHTML: "x", font: .current,
                        files: [], extraAttachments: [], draft: ComposeDraft(), fixEnabled: true), options: FixOptions())
                    check("S-006 잘못된 주소는 보내기 전에 막는다", false)
                } catch {
                    check("S-006 잘못된 주소는 보내기 전에 막는다",
                          (error as? ComposeSender.Problem) == .invalidAddresses(["잘못된 주소"]))
                }
                try? FileManager.default.removeItem(at: nfdFile)
            }

            // S-019: 위아래 메일로 옮기기 (Space가 본문 끝에서 쓰는 규칙). 대화별이면 대화 단위로 (S-025).
            let order = model.navigationOrder
            if order.count >= 2 {
                await open(order[0])
                check("S-019 다음 메일로 옮긴다", model.selectAdjacent(1) && model.selectedMessageID == order[1])
                check("S-019 이전 메일로 돌아온다", model.selectAdjacent(-1) && model.selectedMessageID == order[0])
                check("S-019 맨 위에서 위로는 그대로", !model.selectAdjacent(-1) && model.selectedMessageID == order[0])
                try? await Task.sleep(for: .seconds(0.4))
            }

            // S-018: 읽은 메일의 주소로 자동완성
            let found = model.addressBook.suggestions(for: "민지")
            check("S-018 읽은 메일의 주소가 자동완성에 나온다", found.first?.address == "minji.kim@fabrikam.com")
            check("S-018 내 주소는 자동완성에 없다",
                  model.addressBook.suggestions(for: "me@").allSatisfy { $0.address != DemoMailService.myAddress })
            check("S-018 고르면 마지막 항목이 주소로 바뀐다",
                  AddressBook.complete("a@b.com, 민지", with: MailAddress(name: "김민지", address: "minji.kim@fabrikam.com"))
                      == "a@b.com, 김민지 <minji.kim@fabrikam.com>, ")

            // S-017: 끌어다 놓기와 파일 선택이 같이 쓰는 규칙 (실제 파일로)
            let dropDir = FileManager.default.temporaryDirectory.appending(path: "selftest-drop", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: dropDir.appending(path: "폴더"), withIntermediateDirectories: true)
            let dropFile = dropDir.appending(path: "현장사진.jpg")
            try? Data([1]).write(to: dropFile)
            let merged = AttachmentList.merge([], adding: [dropFile, dropFile, dropDir.appending(path: "폴더")])
            check("S-017 같은 파일은 한 번만 첨부된다", merged.files == [dropFile])
            check("S-017 폴더는 건너뛰고 알린다", merged.skipped == ["폴더"])
            try? FileManager.default.removeItem(at: dropDir)

            // S-011, S-012
            await open("m2")
            let countBefore = model.messages.count
            await model.archiveSelected()
            check("S-011 보관하면 목록에서 사라진다", model.messages.count == countBefore - 1 && !model.messages.contains { $0.id == "m2" })
            check("S-011 다음 메일이 선택된다", model.selectedMessageID != nil)
            let undo = UndoManager()
            undo.groupsByEvent = false
            undo.beginUndoGrouping()
            await model.deleteSelected(undoManager: undo)
            undo.endUndoGrouping()
            check("S-012 지우면 목록에서 사라진다", model.messages.count == countBefore - 2)
            check("S-012 되돌리기가 등록된다", undo.canUndo)
            undo.undo()
            try? await Task.sleep(for: .seconds(0.8))
            check("S-012 ⌘Z로 지운 메일이 돌아온다", model.messages.count == countBefore - 1)

            // S-011: 보관도 ⌘Z로 되돌린다
            let archiveUndo = UndoManager()
            archiveUndo.groupsByEvent = false
            let beforeArchive = model.messages.count
            archiveUndo.beginUndoGrouping()
            await model.archiveSelected(undoManager: archiveUndo)
            archiveUndo.endUndoGrouping()
            check("S-011 보관하면 되돌리기가 등록된다", archiveUndo.canUndo && model.messages.count < beforeArchive)
            archiveUndo.undo()
            try? await Task.sleep(for: .seconds(0.8))
            check("S-011 ⌘Z로 보관한 메일이 돌아온다", model.messages.count == beforeArchive)

            // S-014
            let listCount = model.messages.count
            model.searchText = "견적"
            await model.loadMessages()
            check("S-014 검색은 맞는 메일만 보인다",
                  !model.messages.isEmpty && model.messages.allSatisfy { $0.title.contains("견적") })
            model.searchText = ""
            await model.loadMessages()
            check("S-014 검색어를 지우면 원래 목록", model.messages.count == listCount)

            // S-015
            if let keep = model.messages.first?.id {
                await open(keep)
                await model.refresh()
                check("S-015 새로고침해도 선택이 남는다", model.selectedMessageID == keep)
            }

            // S-009
            let store = model.signatures
            let added = store.add()
            check("S-009 서명을 추가하면 끝에 생긴다", store.signatures.last?.id == added.id)
            store.setRule(.forward, to: added.id)
            store.delete(id: added.id)
            check("S-009 지운 서명은 기본 규칙에서도 빠진다", store.ruleSelection(.forward) == nil)
            check("S-009 서명은 파일로 저장된다", store.fileExists)

            // S-021: 이 계정만의 기본 서명
            let me = model.auth.email
            let short = store.signatures.first { $0.name == "간단 서명" }
            if let short {
                store.setChoice(.signature(short.id), kind: .new, account: me)
                check("S-021 계정 규칙이 모든 계정 규칙보다 앞선다", store.defaultSignature(kind: .new, account: me)?.id == short.id)
                store.setChoice(.inherit, kind: .new, account: me)
                check("S-021 따르기를 고르면 모든 계정 규칙으로 돌아간다",
                      store.defaultSignature(kind: .new, account: me)?.name == "회사 서명")
                store.setChoice(.none, kind: .forward, account: me)
                check("S-021 계정에서 없음을 고르면 서명을 넣지 않는다", store.defaultSignature(kind: .forward, account: me) == nil)
                store.setChoice(.inherit, kind: .forward, account: me)
            }

            // S-022: 초안 저장, 이어서 쓰기, 보내면 정리, 버리기
            // 클로저 안의 async 지역 함수는 메인 액터를 물려받지 않는다. model은 메인 액터 것이므로 명시한다.
            @MainActor func draftCount() async -> Int {
                (try? await model.service.messages(folderID: "drafts", search: nil).messages.count) ?? -1
            }
            let draftsBefore = await draftCount()
            let c = ComposeModel(draft: ComposeDraft())
            await c.setUp(app: model, fixDefault: true)
            check("S-022 아무것도 안 쓴 창은 저장할 것이 없다", !c.hasUnsavedChanges)
            c.to = "잘못된 주소"
            c.subject = "초안 테스트"
            check("S-022 고치면 저장할 것이 생긴다", c.hasUnsavedChanges)
            let firstSave = await c.saveDraft(app: model)
            let afterFirst = await draftCount()
            check("S-022 주소가 틀려도 초안으로 저장된다",
                  firstSave && c.savedDraftID != nil && afterFirst == draftsBefore + 1)
            c.subject = "초안 테스트 2"
            await c.saveDraft(app: model)
            let afterSecond = await draftCount()
            check("S-022 다시 저장하면 초안을 바꾸고 늘리지 않는다", afterSecond == draftsBefore + 1)
            check("S-022 저장한 뒤에는 저장할 것이 없다", !c.hasUnsavedChanges)

            model.selectedFolderID = "drafts"
            try? await Task.sleep(for: .seconds(0.5))
            if let savedID = c.savedDraftID {
                await open(savedID)
                let resumed = model.resumeDraft()
                check("S-022 초안을 이어서 쓰면 제목과 초안 id가 이어진다",
                      resumed?.subject == "초안 테스트 2" && resumed?.draftMessageID == savedID)
                if let resumed {
                    let r = ComposeModel(draft: resumed)
                    await r.setUp(app: model, fixDefault: true)
                    r.to = "client@x.com"
                    let sentOK = await r.send(app: model)
                    let afterSend = await draftCount()
                    check("S-022 이어 쓴 초안을 보내면 임시 보관함에서 지워진다", sentOK && afterSend == draftsBefore)
                }
            }
            let thrown = ComposeModel(draft: ComposeDraft())
            await thrown.setUp(app: model, fixDefault: true)
            thrown.subject = "버릴 메일"
            await thrown.saveDraft(app: model)
            await thrown.discard(app: model)
            let afterDiscard = await draftCount()
            check("S-022 삭제하면 저장된 초안도 지우고 다시 저장하지 않는다",
                  afterDiscard == draftsBefore && !thrown.hasUnsavedChanges)

            // S-083 창을 닫을 때 저장할지 묻고, 고른 대로 남기거나 버린다
            let blank = ComposeModel(draft: ComposeDraft())
            await blank.setUp(app: model, fixDefault: true)
            check("S-083 아무것도 안 쓴 창은 묻지 않고 닫는다", !blank.needsCloseConfirmation)
            let typed = ComposeModel(draft: ComposeDraft())
            await typed.setUp(app: model, fixDefault: true)
            typed.subject = "닫을 때 버릴 메일"
            check("S-083 쓰던 창은 닫을 때 묻는다", typed.needsCloseConfirmation)
            await typed.saveDraft(app: model)   // 30초 자동 저장이 이미 됐다고 친다
            check("S-083 자동 저장된 새 메시지도 묻는다", typed.needsCloseConfirmation)
            // 자동 저장은 메인 스레드 밖에서: 저장되고, 순서가 뒤바뀌어도 오래된 저장이 새 사본을 덮지 않는다
            let offMain = ComposeModel(draft: ComposeDraft())
            await offMain.setUp(app: model, fixDefault: true)
            offMain.subject = "메인 밖 저장"
            let offMainSaved = await offMain.saveLocallyOffMain(app: model)
            check("성능: 쓰는 중 자동 저장은 메인 스레드 밖에서 이 Mac에 저장한다",
                  offMainSaved && PendingDrafts.load(offMain.draft.id)?.subject == "메인 밖 저장" && !offMain.hasUnsavedLocalChanges)
            offMain.beginDiscard()
            check("버리면 이 Mac 사본도 바로 지운다", PendingDrafts.load(offMain.draft.id) == nil)
            let seq = LocalSaveSequencer()
            let first = seq.begin()
            let second = seq.begin()
            check("성능: 먼저 시작한 저장은 나중 저장이 시작되면 쓰지 못한다",
                  !seq.writeIfCurrent(first) { true } && seq.writeIfCurrent(second) { true })
            let beforeRemove = seq.begin()
            seq.invalidate()
            check("성능: 사본을 지운 뒤에는 진행 중이던 저장이 쓰지 못한다", !seq.writeIfCurrent(beforeRemove) { true })

            // 창을 먼저 닫을 수 있게, 버리기의 바로 끝나는 부분은 서버를 기다리지 않는다
            let quickStart = Date()
            typed.beginDiscardChanges()
            check("S-083 '저장 안 함'은 서버를 기다리지 않고 바로 끝난다 (창이 바로 닫힌다)",
                  typed.finished && Date().timeIntervalSince(quickStart) < 0.05 && !typed.needsCloseConfirmation)
            await typed.finishDiscardChanges(app: model)
            await typed.windowClosed(app: model)
            let afterNoSave = await draftCount()
            check("S-083 '저장 안 함'이면 자동 저장된 초안과 이 Mac 사본까지 버린다",
                  afterNoSave == draftsBefore && PendingDrafts.load(typed.draft.id) == nil && !typed.needsCloseConfirmation)
            let kept = ComposeModel(draft: ComposeDraft())
            await kept.setUp(app: model, fixDefault: true)
            kept.subject = "닫을 때 저장할 메일"
            let keptOK = await kept.saveDraft(app: model)
            await kept.windowClosed(app: model)
            let afterSave = await draftCount()
            check("S-083 '저장'이면 임시 보관함에 남는다", keptOK && afterSave == draftsBefore + 1)
            if let keptID = kept.savedDraftID {
                var again = ComposeDraft()
                again.subject = "닫을 때 저장할 메일"
                again.draftMessageID = keptID
                let reopened = ComposeModel(draft: again)
                await reopened.setUp(app: model, fixDefault: true)
                check("S-083 고치지 않은 초안은 묻지 않고, 30초 자동 저장도 하지 않는다",
                      !reopened.needsCloseConfirmation && !reopened.autosavesToServer)
                reopened.subject = "고쳤다가 버림"
                reopened.saveLocally(app: model)
                await reopened.discardChanges(app: model)
                await reopened.windowClosed(app: model)
                let subjects = (try? await model.service.messages(folderID: "drafts", search: nil).messages.map(\.subject)) ?? []
                check("S-083 다시 연 초안에서 '저장 안 함'이면 고친 것만 버리고 초안은 그대로",
                      subjects.contains("닫을 때 저장할 메일") && !subjects.contains("고쳤다가 버림")
                      && PendingDrafts.load(again.id) == nil)
                try? await model.service.deleteMessage(id: keptID)
            } else {
                check("S-083 '저장'이면 초안 id가 생긴다", false)
            }

            // 편집 > 첨부 파일 > 모든 첨부 파일 제거 (S-074)
            let withFiles = ComposeModel(draft: ComposeDraft())
            await withFiles.setUp(app: model, fixDefault: true)
            withFiles.addFiles([URL(fileURLWithPath: "/etc/hosts")])
            let hadFiles = withFiles.hasAttachments
            withFiles.removeAllAttachments()
            check("S-074 모든 첨부 파일 제거", hadFiles && !withFiles.hasAttachments)
            await withFiles.discard(app: model)

            // S-072: 인터넷이 없어도 초안이 이 Mac에 저장되고, 연결되면 임시 보관함에 올라간다
            let draftsBeforeOffline = await draftCount()
            let off = ComposeModel(draft: ComposeDraft())
            await off.setUp(app: model, fixDefault: true)
            off.subject = "오프라인 초안"
            off.saveLocally(app: model)
            check("S-072 쓰면 바로 이 Mac에 저장된다", PendingDrafts.load(off.draft.id)?.subject == "오프라인 초안")
            demo.simulateOffline = true
            off.subject = "오프라인 초안 2"
            let offSaved = await off.saveDraft(app: model)
            check("S-072 오프라인에 저장해도 오류 없이 이 Mac에 남는다",
                  offSaved && off.error == nil && off.savedOnlyOnMac
                      && PendingDrafts.load(off.draft.id)?.subject == "오프라인 초안 2", off.error ?? "")
            demo.simulateOffline = false
            await off.saveDraft(app: model)
            let afterOnline = await draftCount()
            check("S-072 연결되면 임시 보관함에 올리고 이 Mac 사본은 지운다",
                  !off.savedOnlyOnMac && off.savedDraftID != nil && PendingDrafts.load(off.draft.id) == nil
                      && afterOnline == draftsBeforeOffline + 1)
            await off.discard(app: model)

            let closed = ComposeModel(draft: ComposeDraft())
            await closed.setUp(app: model, fixDefault: true)
            closed.subject = "오프라인에 닫은 초안"
            demo.simulateOffline = true
            await closed.windowClosed(app: model)
            check("S-072 오프라인에 창을 닫아도 이 Mac에 남는다",
                  PendingDrafts.load(closed.draft.id) != nil && !model.openComposeIDs.contains(closed.draft.id))
            // 인터넷이 없는 채로 임시 보관함을 열면 그 초안이 보이고, 열어서 이어 쓸 수 있다
            let pendingRow = PendingDrafts.prefix + closed.draft.id.uuidString
            model.selectedFolderID = "drafts"
            try? await Task.sleep(for: .seconds(0.5))
            await model.loadMessages()
            check("S-072 오프라인에 닫은 초안이 임시 보관함에 바로 보인다",
                  model.messages.contains { $0.id == pendingRow }, model.messages.map(\.id).joined(separator: ","))
            await open(pendingRow)
            check("S-072 그 초안을 열면 본문이 보인다", model.detail?.subject == "오프라인에 닫은 초안" && model.detailBody != nil)
            if let again = model.resumeDraft() {
                check("S-072 이어 쓰면 같은 초안을 고친다", again.id == closed.draft.id && again.subject == "오프라인에 닫은 초안")
                let r = ComposeModel(draft: again)
                await r.setUp(app: model, fixDefault: true)
                check("S-072 다시 연 초안은 아직 이 Mac에만 있다고 안다", r.savedOnlyOnMac)
                r.subject = "오프라인에 고친 초안"
                await r.windowClosed(app: model)
                check("S-072 다시 고쳐 닫으면 같은 파일이 바뀌고 한 줄만 남는다",
                      PendingDrafts.load(closed.draft.id)?.subject == "오프라인에 고친 초안"
                          && model.messages.filter { $0.id == pendingRow }.count == 1)
            } else {
                check("S-072 이어 쓰기 값이 만들어진다", false)
            }
            let tossed = ComposeModel(draft: ComposeDraft())
            await tossed.setUp(app: model, fixDefault: true)
            tossed.subject = "오프라인에 버릴 초안"
            await tossed.windowClosed(app: model)
            await model.move([PendingDrafts.prefix + tossed.draft.id.uuidString], to: "deleteditems",
                             undoManager: nil, undoName: "지우기")
            check("S-072 이 Mac에만 있는 초안을 지우면 파일도 지운다", PendingDrafts.load(tossed.draft.id) == nil)
            model.selectedFolderID = "inbox"
            demo.simulateOffline = false
            await model.uploadPendingDrafts()
            try? await Task.sleep(for: .seconds(0.3))
            let closedDrafts = (try? await model.service.messages(folderID: "drafts", search: nil).messages
                .filter { $0.subject == "오프라인에 고친 초안" }) ?? []
            check("S-072 닫은 창의 초안도 연결되면 임시 보관함에 올라간다",
                  PendingDrafts.load(closed.draft.id) == nil && closedDrafts.count == 1)
            for m in closedDrafts { try? await model.service.deleteMessage(id: m.id) }
            await model.draftsChanged()

            // S-023: 4MB가 넘는 메일 (5MB 첨부)
            let bigDir = FileManager.default.temporaryDirectory.appending(path: "selftest-big", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: bigDir, withIntermediateDirectories: true)
            let bigFile = bigDir.appending(path: "현장 보고서.pdf".decomposedStringWithCanonicalMapping)
            try? Data(count: 5 * 1024 * 1024).write(to: bigFile)
            let draftsBeforeBig = await draftCount()
            let uploadsBefore = demo.uploaded.count
            let big = ComposeModel(draft: ComposeDraft())
            await big.setUp(app: model, fixDefault: true)
            big.to = "client@x.com"
            big.subject = "큰 첨부"
            big.addFiles([bigFile])
            check("S-023 큰 첨부를 넣으면 안내가 보인다", big.hasLargeAttachments)
            let bigSent = await big.send(app: model)
            let draftsAfterBig = await draftCount()
            check("S-023 5MB 첨부가 있는 메일이 보내진다", bigSent, big.error ?? "")
            check("S-023 큰 첨부는 NFC 이름으로 업로드된다",
                  demo.uploaded.count == uploadsBefore + 1 && demo.uploaded.last?.name == "현장 보고서.pdf"
                      && demo.uploaded.last?.size == 5 * 1024 * 1024)
            check("S-023 업로드한 초안은 보내지고 임시 보관함에 남지 않는다",
                  demo.sentDrafts.count == 1 && draftsAfterBig == draftsBeforeBig)
            check("S-023 보낸 뒤 진행 표시가 사라진다", big.uploadFraction == nil && big.uploadStatus == nil)

            let bigDraft = ComposeModel(draft: ComposeDraft())
            await bigDraft.setUp(app: model, fixDefault: true)
            bigDraft.subject = "큰 첨부 초안"
            bigDraft.addFiles([bigFile])
            let bigSaved = await bigDraft.saveDraft(app: model)
            check("S-023 큰 첨부가 있는 메일도 초안으로 저장된다",
                  bigSaved && bigDraft.savedDraftID != nil && demo.uploaded.count == uploadsBefore + 2)
            await bigDraft.discard(app: model)
            try? FileManager.default.removeItem(at: bigDir)

            // S-024: 새 메일 알림과 Dock 배지 (기록만 하는 알리미로)
            if let recorder = model.notifier as? RecordingNotifier {
                // 앱 실행 파일이 같아 사용자 설정을 공유한다. 바꾼 값은 끝에서 되돌린다.
                let defaults = UserDefaults.standard
                let savedNotify = defaults.object(forKey: "notify.newMail")
                let savedBadge = defaults.object(forKey: "notify.badge")
                defaults.set(true, forKey: "notify.newMail")
                defaults.set(true, forKey: "notify.badge")

                await model.prepareNotifications()
                model.selectedFolderID = "inbox"
                try? await Task.sleep(for: .seconds(0.5))
                await model.checkNewMail()
                check("S-024 처음 확인은 기준만 정하고 알리지 않는다", recorder.posted.isEmpty)
                demo.deliver(MailMessage(id: "n1", subject: "새 견적 요청",
                                         from: Recipient(name: "박서준", address: "seojun.park@fabrikam.com"),
                                         receivedDateTime: Date().addingTimeInterval(5),
                                         bodyPreview: "견적 부탁드립니다", isRead: false))
                await model.checkNewMail()
                check("S-024 새 메일이 오면 알림 1건 (보낸 사람, 제목)",
                      recorder.posted.count == 1 && recorder.posted.last?.messageID == "n1"
                          && recorder.posted.last?.title == "박서준" && recorder.posted.last?.subtitle == "새 견적 요청")
                await model.checkNewMail()
                check("S-024 다시 확인해도 알림이 늘지 않는다", recorder.posted.count == 1)
                let unread = model.folders.first { $0.kind == "inbox" }?.unreadItemCount
                check("S-024 Dock 배지는 받은 편지함의 읽지 않은 수",
                      recorder.badge != nil && recorder.badge == DockBadge.label(unread: unread),
                      "badge \(recorder.badge ?? "nil") unread \(unread ?? -1)")

                model.selectedFolderID = "sentitems"
                try? await Task.sleep(for: .seconds(0.5))
                await model.openFromNotification("n1")
                try? await Task.sleep(for: .seconds(0.6))
                check("S-024 알림을 누르면 받은 편지함의 그 메일이 열린다",
                      model.selectedFolderID == "inbox" && model.selectedMessageID == "n1")

                defaults.set(false, forKey: "notify.badge")
                model.updateBadge()
                check("S-024 배지를 끄면 사라진다", recorder.badge == nil)

                if let savedNotify { defaults.set(savedNotify, forKey: "notify.newMail") } else { defaults.removeObject(forKey: "notify.newMail") }
                if let savedBadge { defaults.set(savedBadge, forKey: "notify.badge") } else { defaults.removeObject(forKey: "notify.badge") }
            }

            // S-025: 대화 보관은 이 폴더의 그 대화를 모두 옮긴다 (받은 편지함을 바꾸므로 맨 끝에)
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.5))
            if model.messages.contains(where: { $0.id == "m1" }) {
                await open("m1")
                await model.archiveSelected()
                let archived = (try? await model.service.messages(folderID: "archive", search: nil).messages) ?? []
                check("S-025 대화를 보관하면 그 대화가 모두 옮겨진다",
                      !model.messages.contains { $0.conversationId == "conv-quote" }
                          && archived.filter { $0.conversationId == "conv-quote" }.count == 2)
            }
            if let savedThreaded { defaults.set(savedThreaded, forKey: "list.threaded") } else { defaults.removeObject(forKey: "list.threaded") }

            // S-026: 오프라인에서 저장된 메일 읽기 (저장 설정은 잠깐 켜고 되돌린다)
            let savedCacheSetting = UserDefaults.standard.object(forKey: "cache.enabled")
            UserDefaults.standard.set(true, forKey: "cache.enabled")
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.5))
            await model.refresh()
            let onlineIDs = model.messages.map(\.id)
            if let first = onlineIDs.first {
                await open(first)                 // 본문을 캐시에 남긴다
                let onlineBody = model.detailBody?.content
                demo.simulateOffline = true
                model.selectedMessageID = nil
                await model.refresh()
                check("S-026 오프라인이면 표시가 켜진다", model.isOffline)
                check("S-026 오프라인에서도 저장된 받은 편지함 목록이 보인다", model.messages.map(\.id) == onlineIDs)
                await open(first)
                check("S-026 오프라인에서도 열어 본 메일 본문이 보인다",
                      model.detail?.id == first && model.detailBody?.content == onlineBody)
                model.errorMessage = nil
                await model.archiveSelected()
                check("S-026 오프라인에서 보관은 하지 않고 이유를 알린다",
                      model.messages.contains { $0.id == first } && (model.errorMessage?.contains("오프라인") ?? false))
                model.errorMessage = nil
                let offlineCompose = ComposeModel(draft: ComposeDraft())
                await offlineCompose.setUp(app: model, fixDefault: true)
                offlineCompose.to = "client@x.com"
                let sentOffline = await offlineCompose.send(app: model)
                check("S-026 오프라인에서 보내기는 하지 않고 이유를 알린다",
                      !sentOffline && (offlineCompose.error?.contains("오프라인") ?? false))
                demo.simulateOffline = false
                await model.retryConnection()
                check("S-026 다시 연결되면 오프라인 표시가 꺼진다", !model.isOffline)
                let cacheSize = model.cachedService?.cache?.sizeBytes() ?? 0
                model.cachedService?.clearCache()
                check("S-026 저장된 메일을 지우면 캐시가 비워진다",
                      cacheSize > 0 && (model.cachedService?.cache?.sizeBytes() ?? -1) == 0)
            }
            if let savedCacheSetting {
                UserDefaults.standard.set(savedCacheSetting, forKey: "cache.enabled")
            } else {
                UserDefaults.standard.removeObject(forKey: "cache.enabled")
            }

            // M9: 여러 통 선택, 이동, 깃발, 정크, 폴더
            defaults.set(false, forKey: "list.threaded")   // 한 통씩 보며 검사한다 (끝에서 되돌린다)
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.5))
            await model.refresh()
            if model.messages.count >= 3 {
                let two = Set(model.navigationOrder.prefix(2))
                model.selection = two
                try? await Task.sleep(for: .seconds(0.3))
                check("S-027 여러 통을 고르면 본문 대신 개수가 보인다",
                      model.multipleSelectionCount == 2 && model.selectedMessageID == nil && model.selectedIDs.count == 2)
                let before = model.messages.count
                let multiUndo = UndoManager()
                multiUndo.groupsByEvent = false
                multiUndo.beginUndoGrouping()
                await model.archiveSelected(undoManager: multiUndo)
                multiUndo.endUndoGrouping()
                check("S-027 여러 통을 보관하면 모두 옮겨진다", model.messages.count == before - 2 && two.isDisjoint(with: model.messages.map(\.id)))
                multiUndo.undo()
                try? await Task.sleep(for: .seconds(0.8))
                check("S-027 ⌘Z로 여러 통이 모두 돌아온다", model.messages.count == before)

                model.selection = Set(model.navigationOrder.prefix(2))
                await model.toggleReadSelected()
                let readStates = model.messages.filter { model.selection.contains($0.id) }.map(\.isUnread)
                check("S-027 여러 통 읽음 전환은 모두 같은 상태가 된다", Set(readStates).count == 1)

                // 1.0.2 여러 통을 한 번에 읽음으로: 모두 바뀌고, 사이드바 수가 바뀐 만큼만 준다
                let wasUnread = model.messages.filter(\.isUnread).map(\.id)
                model.selection = Set(model.navigationOrder)
                let picked = model.messages.filter { model.selectedIDs.contains($0.id) }.map(\.id)
                await model.setRead(ids: picked, false)
                let unreadBefore = model.selectedFolder?.unreadItemCount ?? 0
                await model.toggleReadSelected()
                let unreadAfter = model.selectedFolder?.unreadItemCount ?? 0
                check("1.0.2 여러 통을 한 번에 읽음으로 바꾼다",
                      picked.count > 2 && model.messages.filter { picked.contains($0.id) }.allSatisfy { !$0.isUnread },
                      "picked=\(picked.count)")
                check("1.0.2 사이드바 읽지 않은 수가 바꾼 만큼 준다", unreadAfter == max(0, unreadBefore - picked.count),
                      "\(unreadBefore) → \(unreadAfter), \(picked.count)통")
                if let folder = model.selectedFolderID {
                    let server = (try? await model.service.messages(folderID: folder, search: nil))?.messages ?? []
                    check("1.0.2 서버(데모 사서함)에서도 모두 읽음",
                          !server.isEmpty && server.filter { picked.contains($0.id) }.allSatisfy { !$0.isUnread })
                }
                await model.setRead(ids: wasUnread, false)   // 다음 검사를 위해 원래대로

                // 1.0.2 자동 업데이트: 앱 정보에 업데이트 주소(https)와 공개 키가 있고, 테스트 실행에서는 켜지 않는다
                check("1.0.2 업데이트 주소와 공개 키가 앱 정보에 있다", AppUpdater.isConfigured(Bundle.main))
                check("1.0.2 셀프 테스트에서는 업데이트를 확인하지 않는다", !AppUpdater.shared.isAvailable)
                // 1.0.9: 켤 때 한 번만 확인하고, 설치는 창의 "업데이트 설치"를 눌러서
                let gate = LaunchCheckGate()
                let probe = SPUUpdater(hostBundle: Bundle.main, applicationBundle: Bundle.main,
                                       userDriver: SPUStandardUserDriver(hostBundle: Bundle.main, delegate: nil), delegate: nil)
                let firstOK = (try? gate.updater(probe, mayPerform: .updatesInBackground)) != nil
                let secondOK = (try? gate.updater(probe, mayPerform: .updatesInBackground)) != nil
                let manualOK = (try? gate.updater(probe, mayPerform: .updates)) != nil
                check("1.0.9 켜 둔 동안 저절로 하는 확인은 첫 번째만", firstOK && !secondOK, "\(firstOK) \(secondOK)")
                check("1.0.9 업데이트 확인…은 언제나 된다", manualOK)
                check("1.0.9 몰래 받아 끌 때 설치하지 않는다 (창에서 업데이트 설치)",
                      Bundle.main.object(forInfoDictionaryKey: "SUAllowsAutomaticUpdates") as? Bool == false)

                // 1.0.2 맥 Mail처럼: 메뉴는 할 일 하나만, 화면은 서버를 기다리지 않고 바로, 서버가 거절하면 되돌린다
                if let row = model.navigationOrder.first, let target = model.messages.first(where: { $0.id == row }),
                   let folder = model.selectedFolderID {
                    model.selection = [row]
                    await model.setRead(id: target.id, true)
                    check("1.0.2 모두 읽었으면 메뉴는 '읽지 않음으로 표시'", !model.hasUnread(rows: [row]) && !model.selectionHasUnread)
                    await model.setRead(id: target.id, false)
                    check("1.0.2 읽지 않은 메일이 있으면 메뉴는 '읽음으로 표시'", model.hasUnread(rows: [row]) && model.selectionHasUnread)

                    let unreadNow = model.selectedFolder?.unreadItemCount ?? 0
                    func onServer() async -> Bool? {
                        (try? await demo.messages(folderID: folder, search: nil))?.messages.first { $0.id == target.id }?.isUnread
                    }
                    demo.readDelay = .seconds(1)
                    let slow = Task { await model.setRead(id: target.id, true) }
                    try? await Task.sleep(for: .milliseconds(200))
                    let serverStillUnread = await onServer() == true
                    check("1.0.2 느린 서버를 기다리지 않고 화면이 바로 읽음으로 바뀐다",
                          serverStillUnread && model.messages.first { $0.id == target.id }?.isUnread == false
                          && (model.selectedFolder?.unreadItemCount ?? 0) == max(0, unreadNow - 1),
                          "server unread=\(serverStillUnread) count \(unreadNow) → \(model.selectedFolder?.unreadItemCount ?? -1)")
                    // S-081 서버가 아직 바꾸기 전에 새로 고침해도 읽은 메일과 수가 옛 상태로 돌아가지 않는다
                    await model.loadMessages(keepSelection: true)
                    await model.loadFolders()
                    let stillUnreadOnServer = await onServer() == true
                    check("S-081 서버가 반영하기 전에 새로 고쳐도 읽음 표시가 남는다",
                          stillUnreadOnServer && model.messages.first { $0.id == target.id }?.isUnread == false,
                          "server unread=\(stillUnreadOnServer)")
                    check("S-081 서버가 반영하기 전에 새로 고쳐도 사이드바 수가 줄어든 채 남는다",
                          (model.selectedFolder?.unreadItemCount ?? 0) == max(0, unreadNow - 1),
                          "\(unreadNow) → \(model.selectedFolder?.unreadItemCount ?? -1)")
                    _ = await slow.value
                    check("1.0.2 서버도 뒤이어 읽음", await onServer() == false)
                    await model.loadFolders()
                    check("S-081 서버가 반영한 뒤에는 서버의 수를 쓴다",
                          (model.selectedFolder?.unreadItemCount ?? 0) == max(0, unreadNow - 1) && model.readMarks[target.id]?.confirmedAt != nil)

                    demo.simulateOffline = true
                    model.errorMessage = nil
                    let refused = Task { await model.setRead(id: target.id, false) }
                    try? await Task.sleep(for: .milliseconds(200))
                    let shownAtOnce = model.messages.first { $0.id == target.id }?.isUnread == true
                    _ = await refused.value
                    check("1.0.2 서버가 거절하면 화면을 원래대로 되돌린다",
                          shownAtOnce && model.messages.first { $0.id == target.id }?.isUnread == false
                          && (model.selectedFolder?.unreadItemCount ?? 0) == max(0, unreadNow - 1))
                    demo.simulateOffline = false
                    demo.readDelay = .zero
                    model.errorMessage = nil
                    await model.retryConnection()
                }
                await model.setRead(ids: wasUnread, false)   // 다음 검사를 위해 원래대로

                // 1.0.2 많이 골라도 멈추지 않는다: 2,000통(대화 400개)을 대화별로 모두 골라 메뉴를 계산해도 0.5초 안에.
                // 예전에는 메일마다 고른 메일 목록을 다시 계산해(대화마다 목록 전체를 또 훑어) 실제 계정에서 앱이 멈췄다.
                do {
                    let savedMessages = model.messages
                    let savedSelection = model.selection
                    let savedThreaded = UserDefaults.standard.object(forKey: "list.threaded")
                    UserDefaults.standard.set(true, forKey: "list.threaded")
                    let base = Date()
                    model.messages = (0..<2000).map { (i: Int) -> MailMessage in
                        let received = base.addingTimeInterval(-Double(i) * 60)
                        return MailMessage(id: "perf-\(i)", conversationId: "conv-\(i % 400)", subject: "perf \(i)", from: nil,
                                           receivedDateTime: received, isRead: i % 3 == 0)
                    }
                    model.selection = Set(model.navigationOrder)
                    let clock = ContinuousClock()
                    var picked = 0
                    var unread = false
                    let took = clock.measure {
                        picked = model.selectedIDs.count
                        model.updateMenu()
                        unread = model.selectionHasUnread && model.hasUnread(rows: model.selection)
                    }
                    check("1.0.2 2,000통을 대화별로 모두 골라도 메뉴 계산이 0.5초 안에 끝난다",
                          picked == 2000 && unread && took < .milliseconds(500), "\(picked)통, \(took)")
                    model.selection = savedSelection
                    model.messages = savedMessages
                    if let savedThreaded { UserDefaults.standard.set(savedThreaded, forKey: "list.threaded") }
                    else { UserDefaults.standard.removeObject(forKey: "list.threaded") }
                    try? await Task.sleep(for: .milliseconds(300))
                }

                // 1.0.2 "읽지 않음" 필터: 읽음이 된 메일은 목록에서 빠지고, 보고 있는 메일은 다른 메일로 넘어갈 때 빠진다 (맥 Mail)
                do {
                    let savedThreaded = UserDefaults.standard.object(forKey: "list.threaded")
                    UserDefaults.standard.set(false, forKey: "list.threaded")
                    let all = model.messages.map(\.id)
                    await model.setRead(ids: all, false)
                    model.listFilter.unread = true
                    await model.loadMessages(keepSelection: false)
                    if model.messages.count >= 3 {
                        let a = model.messages[0].id, b = model.messages[1].id
                        model.selectedMessageID = a
                        try? await Task.sleep(for: .milliseconds(300))
                        await model.setRead(ids: [a, b], true)
                        try? await Task.sleep(for: .milliseconds(200))
                        let ids = model.messages.map(\.id)
                        check("1.0.2 읽지 않음 필터: 읽음으로 바꾼 메일은 목록에서 빠진다", !ids.contains(b), ids.joined(separator: ","))
                        check("1.0.2 읽지 않음 필터: 보고 있는 메일은 읽어도 남는다", ids.contains(a))
                        model.selectedMessageID = model.messages.first { $0.id != a }?.id
                        try? await Task.sleep(for: .milliseconds(300))
                        check("1.0.2 읽지 않음 필터: 다른 메일로 넘어가면 읽은 메일이 빠진다",
                              !model.messages.contains { $0.id == a })
                    } else {
                        check("1.0.2 읽지 않음 필터 검사에 메일이 세 통 이상 있다", false, "\(model.messages.count)")
                    }
                    model.listFilter = MailFilter()
                    await model.loadMessages(keepSelection: false)
                    await model.setRead(ids: all, true)
                    await model.setRead(ids: wasUnread, false)
                    if let savedThreaded { UserDefaults.standard.set(savedThreaded, forKey: "list.threaded") }
                    else { UserDefaults.standard.removeObject(forKey: "list.threaded") }
                    try? await Task.sleep(for: .milliseconds(300))
                }

                // S-028 다른 폴더로 옮기기
                let moving = model.navigationOrder[0]
                model.selection = [moving]
                let moveUndo = UndoManager()
                moveUndo.groupsByEvent = false
                moveUndo.beginUndoGrouping()
                await model.dropped([moving], onto: "projects", undoManager: moveUndo)
                moveUndo.endUndoGrouping()
                let inProjects = (try? await model.service.messages(folderID: "projects", search: nil).messages.count) ?? 0
                check("S-028 끌어다 놓으면 그 폴더로 옮겨진다", !model.messages.contains { $0.id == moving } && inProjects == 1)
                moveUndo.undo()
                try? await Task.sleep(for: .seconds(0.8))
                let backInProjects = (try? await model.service.messages(folderID: "projects", search: nil).messages.count) ?? -1
                check("S-028 ⌘Z로 원래 폴더로 돌아온다", backInProjects == 0 && model.messages.count == before)

                // S-029 깃발
                let flagging = model.navigationOrder[0]
                model.selection = [flagging]
                await model.toggleFlagSelected()
                check("S-029 깃발을 달면 목록에 깃발이 보인다", model.messages.first { $0.id == flagging }?.isFlagged == true)
                model.selectedFolderID = FolderOrder.flaggedID
                try? await Task.sleep(for: .seconds(0.5))
                check("S-029 깃발 표시에 모인다", model.messages.map(\.id) == [flagging])
                model.selection = [flagging]
                await model.toggleFlagSelected()
                check("S-029 깃발을 떼면 깃발 표시에서 빠진다", model.messages.isEmpty)

                // S-030 정크
                model.selectedFolderID = "inbox"
                try? await Task.sleep(for: .seconds(0.5))
                let junking = model.navigationOrder[0]
                model.selection = [junking]
                await model.toggleJunkSelected(undoManager: nil)
                let junkCount = (try? await model.service.messages(folderID: "junkemail", search: nil).messages.count) ?? 0
                check("S-030 정크로 표시하면 정크 메일 폴더로 간다", !model.messages.contains { $0.id == junking } && junkCount == 1)
                model.selectedFolderID = "junkemail"
                try? await Task.sleep(for: .seconds(0.5))
                model.selection = Set(model.navigationOrder.prefix(1))
                await model.toggleJunkSelected(undoManager: nil)
                let junkAfter = (try? await model.service.messages(folderID: "junkemail", search: nil).messages.count) ?? -1
                check("S-030 정크 아님은 받은 편지함으로 돌려놓는다", junkAfter == 0)

                // S-031 폴더
                check("S-031 하위 폴더는 부모 아래에 들여 쓴다",
                      model.folders.firstIndex { $0.id == "projects-2024" } == (model.folders.firstIndex { $0.id == "projects" } ?? -9) + 1
                          && model.folders.first { $0.id == "projects-2024" }?.depth == 1)
                let made = await model.createFolder(named: "셀프 테스트", parentID: "projects")
                check("S-031 새 폴더를 만들면 사이드바에 생기고 골라진다",
                      made != nil && model.selectedFolderID == made?.id && model.folders.contains { $0.displayName == "셀프 테스트" })
                if let made {
                    let folder = model.folders.first { $0.id == made.id } ?? made
                    await model.renameFolder(folder, to: "셀프 테스트 2")
                    check("S-031 이름을 바꾸면 바뀐다", model.folders.first { $0.id == made.id }?.displayName == "셀프 테스트 2")
                    let renamed = model.folders.first { $0.id == made.id } ?? made
                    await model.deleteFolder(renamed)
                    check("S-031 지우면 사라진다", !model.folders.contains { $0.id == made.id })
                }
                let inbox = model.folders.first { $0.kind == "inbox" }
                check("S-031 기본 폴더는 이름 변경·지우기를 할 수 없다", inbox?.isEditable == false)
            }
            if let savedThreaded { defaults.set(savedThreaded, forKey: "list.threaded") } else { defaults.removeObject(forKey: "list.threaded") }

            // M11: 첨부 끌어 저장, 보내기 취소, 예약 보내기, 회의 초대
            let dragged = FileAttachment(id: "drag-1", name: "보고서.pdf".decomposedStringWithCanonicalMapping,
                                         contentType: "application/pdf", size: 3, isInline: false, contentBytes: "AQID")
            let provider = model.dragProvider(for: dragged)
            check("S-035 첨부를 끌면 NFC 이름의 파일을 넘긴다",
                  provider.suggestedName == "보고서.pdf" && !provider.registeredTypeIdentifiers.isEmpty)
            // 놓는 쪽(작성 창)이 작성 창과 같은 길(ComposeView.receiveFiles)로 파일 주소를 받아 첨부한다
            let dropTarget = ComposeModel(draft: ComposeDraft())
            let accepted = ComposeView.receiveFiles([provider]) { dropTarget.addFiles($0) }
            try? await Task.sleep(for: .seconds(0.5))
            let droppedURL = dropTarget.files.first
            check("받은 메일의 첨부를 끌어 작성 창에 놓으면 첨부가 된다",
                  accepted && droppedURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
                      && droppedURL?.lastPathComponent == "보고서.pdf",
                  "\(accepted) \(droppedURL?.path ?? "nil")")

            // 받지 않은 첨부를 Graph 요청 없이(데모·IMAP) 끌면 메인 스레드에서 받아 넘기지 않는다: 놓는 쪽이 메인 스레드를
            // 멈추고 기다려 앱이 멈췄다 (20MB 첨부를 Finder로 끌 때, 2026-12-25). 빈 끌기와 안내만 돌려준다.
            model.noticeMessage = nil
            let unloaded = FileAttachment(id: "drag-big", name: "큰 파일.zip", contentType: "application/zip",
                                          size: 20 * 1024 * 1024, isInline: false, contentBytes: nil)
            let lazy = model.dragProvider(for: unloaded, messageID: "selftest-no-message")
            check("받지 않은 큰 첨부를 바로 받을 수 없으면 메인 스레드에서 받아 넘기지 않고 안내한다",
                  lazy.registeredTypeIdentifiers.isEmpty && model.noticeMessage?.contains("큰 파일.zip") == true,
                  "\(lazy.registeredTypeIdentifiers) \(model.noticeMessage ?? "nil")")
            model.noticeMessage = nil

            // WebKit image drags can supply TIFF bytes without a file URL.
            if let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                bitmap.setColor(.red, atX: 0, y: 0)
                let tiff = bitmap.tiffRepresentation
                let html = tiff.flatMap { RichTextController.imageHTML($0, name: "본문.tiff") } ?? ""
                let processed = HTMLProcessor.process(html: html, convertBodyImagesToAttachments: false)
                check("끌어온 TIFF 그림을 표시할 수 있는 인라인 PNG로 저장한다",
                      html.contains("data:image/png;base64,") && processed.html.contains("cid:")
                          && processed.images.first?.filename == "본문.png"
                          && processed.images.first?.contentID != nil)
            } else {
                check("끌어온 그림 검사에 사용할 TIFF를 준비한다", false)
            }

            // 다른 메일의 같은 이름 첨부는 다른 임시 파일 (앞부분이 같은 Exchange id라도 서로 덮어쓰지 않게)
            let sameA = FileAttachment(id: String(repeating: "A", count: 80) + "/one", name: "같은.xlsx", contentType: nil,
                                       size: 3, isInline: false, contentBytes: "AQID")
            let sameB = FileAttachment(id: String(repeating: "A", count: 80) + "/two", name: "같은.xlsx", contentType: nil,
                                       size: 3, isInline: false, contentBytes: "BAUG")
            let pathA = model.previewFile(for: sameA), pathB = model.previewFile(for: sameB)
            check("다른 메일의 같은 이름 첨부는 서로 덮어쓰지 않는다",
                  pathA != nil && pathA != pathB && pathA.flatMap { try? Data(contentsOf: $0) } == Data([1, 2, 3]))

            let undoable = ComposeModel(draft: ComposeDraft())
            await undoable.setUp(app: model, fixDefault: true)
            undoable.to = "client@x.com"
            undoable.subject = "보내기 취소 테스트"
            let sentBeforeUndo = demo.sent.count
            let pending = Task { await undoable.send(app: model, undoDelay: 3) }
            try? await Task.sleep(for: .seconds(1.2))
            check("S-036 보내기를 누르면 남은 초를 센다", (undoable.sendCountdown ?? 0) > 0)
            undoable.cancelSend()
            let undoneResult = await pending.value
            check("S-036 보내기 취소를 누르면 보내지 않고 창에 남는다",
                  !undoneResult && demo.sent.count == sentBeforeUndo && undoable.sendCountdown == nil && undoable.error == nil)
            let sentAfterWait = await undoable.send(app: model, undoDelay: 1)
            check("S-036 기다린 시간이 지나면 보낸다", sentAfterWait && demo.sent.count == sentBeforeUndo + 1)
            // S-085: 보내기 취소 창의 "지금 보내기"는 기다리지 않고 보낸다
            let sentBeforeNow = demo.sent.count
            let started = ContinuousClock.now
            let pendingNow = Task { await undoable.send(app: model, undoDelay: 20) }
            try? await Task.sleep(for: .seconds(0.5))
            check("S-085 보내기 취소 창이 남은 초와 전체 초를 안다",
                  undoable.sendCountdown == 20 && undoable.sendCountdownTotal == 20, "\(undoable.sendCountdown ?? -1)")
            undoable.sendNow()
            let sentNow = await pendingNow.value
            check("S-085 지금 보내기를 누르면 바로 보내고 창이 사라진다",
                  sentNow && demo.sent.count == sentBeforeNow + 1 && undoable.sendCountdown == nil
                      && ContinuousClock.now - started < .seconds(3))

            let later = ComposeModel(draft: ComposeDraft())
            await later.setUp(app: model, fixDefault: true)
            later.to = "client@x.com"
            later.subject = "예약 테스트"
            let tooSoon = await later.schedule(app: model, at: Date().addingTimeInterval(20))
            check("S-037 1분 안의 시각은 예약하지 않는다", !tooSoon && later.error != nil)
            later.error = nil
            let when = Date().addingTimeInterval(3_600)
            let scheduledBefore = demo.scheduled.count
            let scheduledOK = await later.schedule(app: model, at: when)
            check("S-037 예약하면 지연 발송 시각을 붙여 초안으로 보낸다",
                  scheduledOK && demo.scheduled.count == scheduledBefore + 1 && demo.scheduled.last?.at == when
                      && demo.sentDrafts.contains(demo.scheduled.last?.id ?? "-"))

            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.5))
            await model.refresh()
            if let invite = model.messages.first(where: \.isMeetingRequest) {
                await open(invite.id)
                check("S-038 회의 초대를 열면 일정이 보인다",
                      model.detail?.event?.location?.displayName == "3층 회의실" && !(model.detail?.event?.whenText().isEmpty ?? true))
                await model.respondToMeeting(.accept)
                check("S-038 수락하면 서버에서 다시 읽은 상태가 보인다",
                      model.detail?.event?.response == .accept && model.errorMessage == nil)
                await model.respondToMeeting(.tentativelyAccept)
                check("S-038 수락한 뒤 미정으로 바꿀 수 있다", model.detail?.event?.response == .tentativelyAccept)
                check("S-056 데모·셀프 테스트에서는 맥 캘린더를 건드리지 않는다", model.macCalendarStatus.isEmpty)
                try? await Task.sleep(for: .seconds(0.1))   // 메뉴 상태는 다음 차례에 발행된다
                check("S-056 회의 초대면 메시지 > 맥 캘린더에 추가가 켜진다", MenuState.shared.snapshot.isMeeting)
                if let event = model.detail?.event {
                    let entry = CalendarEntry(event: event, fallbackTitle: model.detail?.subject)
                    check("S-056 회의를 맥 캘린더 일정으로 바꾼다 (제목, 시각, 장소)",
                          entry != nil && entry?.location == "3층 회의실" && (entry?.end ?? .distantPast) > (entry?.start ?? .distantFuture))
                }
            } else {
                check("S-038 데모 받은 편지함에 회의 초대가 있다", false)
            }

            // M12: 규칙, 자동 응답 (설정 화면이 쓰는 서비스 호출 그대로)
            let ruleDraft = RuleDraft(name: "견적 메일", field: .subject, text: "견적", action: .move(folderID: "projects"))
            if let made = try? await model.service.createRule(ruleDraft.rule(sequence: 1)) {
                let listed = (try? await model.service.rules()) ?? []
                check("S-039 규칙을 만들면 목록에 보인다", listed.contains { $0.id == made.id && $0.actions?.moveToFolder == "projects" })
                try? await model.service.setRule(id: made.id, enabled: false)
                let toggled = (try? await model.service.rules())?.first { $0.id == made.id }
                check("S-039 규칙을 끌 수 있다", toggled?.isEnabled == false)
                try? await model.service.deleteRule(id: made.id)
                let afterDelete = (try? await model.service.rules()) ?? []
                check("S-039 규칙을 지우면 사라진다", !afterDelete.contains { $0.id == made.id })
            } else {
                check("S-039 규칙을 만든다", false)
            }
            // S-080 설정의 메시지 서체가 작성 창 편집기와 보내는 메일의 기본 서체가 된다
            let nanum = MessageFont(family: "Nanum Gothic", size: 16)
            check("S-080 보내는 메일 본문에 메시지 서체가 들어간다",
                  ComposeSender.wrap("<p>안녕</p>", font: nanum).contains("<body style=\"font-family:'Nanum Gothic',-apple-system,'Apple SD Gothic Neo',sans-serif;font-size:16px\">"))
            check("S-080 작성 창 편집기의 기본 서체가 메시지 서체다",
                  RichTextController.editorPage(font: nanum).contains("body{font-family:'Nanum Gothic'")
                  && !RichTextController.editorPage(font: nanum).contains("font:14px"))
            check("S-080 시스템 서체면 시스템 서체를 쓴다",
                  MessageFont().css == "font-family:-apple-system,'Apple SD Gothic Neo',sans-serif;font-size:14px")
            check("S-080 서체 이름의 따옴표·꺾쇠는 HTML을 깨지 않게 뺀다",
                  !MessageFont(family: "A\"><script>", size: 14).css.contains("\"") && !MessageFont(family: "A\"><script>", size: 14).css.contains("<"))
            check("S-080 읽기 화면도 같은 서체 규칙을 쓴다",
                  ReadingStyle(family: "Nanum Gothic", size: 16).css.contains("body{\(nanum.css)}"))

            // S-078 스마트 메일상자: iCloud·Gmail은 읽지 않음·깃발·기간만 서버 SEARCH로 좁히고,
            // 보낸 사람·제목의 "포함"은 머리글을 받아 앱이 건다 (서버 검색은 낱말·한글을 놓쳤다)
            func rendered(_ parts: [IMAPPart]) -> String {
                parts.map { if case .text(let t) = $0 { t } else { "{literal}" } }.joined()
            }
            let allBox = SmartMailbox(name: "a", conditions: [.init(field: .sender, value: "kim"), .init(field: .unread),
                                                              .init(field: .attachments)])
            check("S-078 '모두' 조건은 서버가 정확히 거는 것만 서버에 묻는다",
                  rendered(IMAPMailService.searchCriteria(SmartQuery(smart: allBox))) == "UNSEEN")
            check("S-078 보낸 사람·첨부 조건은 머리글을 받아 앱이 건다",
                  IMAPMailService.screenItems(SmartQuery(smart: allBox))?.contains("ENVELOPE BODY.PEEK[HEADER.FIELDS (IMPORTANCE X-PRIORITY)] BODYSTRUCTURE") == true)
            let anyFlags = SmartMailbox(name: "b", matchAll: false, conditions: [.init(field: .flagged), .init(field: .unread)])
            check("S-078 '하나라도' 조건은 OR로 묶고 앱이 다시 걸지 않는다",
                  rendered(IMAPMailService.searchCriteria(SmartQuery(smart: anyFlags))) == "OR (FLAGGED) (UNSEEN)"
                  && IMAPMailService.screenItems(SmartQuery(smart: anyFlags)) == nil)
            let anyBox = SmartMailbox(name: "c", matchAll: false, conditions: [.init(field: .flagged), .init(field: .subject, value: "견적")])
            check("S-078 '하나라도'에 제목 조건이 있으면 모든 메일의 머리글에서 앱이 거른다",
                  rendered(IMAPMailService.searchCriteria(SmartQuery(smart: anyBox))) == "ALL")
            check("S-078 UID 목록을 범위로 줄인다", IMAPMailService.uidSet([7, 1, 2, 3, 9, 10]) == "1:3,7,9:10")
            // 스마트 메일상자를 고르면 바로 전 상자의 목록이 남아 있지 않다
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(1))
            let smartBox = SmartMailbox(name: "견적 메일", conditions: [.init(field: .subject, value: "견적")])
            model.mailboxes.save(smartBox)
            model.selectedFolderID = smartBox.id
            try? await Task.sleep(for: .seconds(1.5))
            check("S-078 스마트 메일상자는 조건에 맞는 메일만 보인다",
                  !model.messages.isEmpty && model.messages.allSatisfy { $0.subject?.contains("견적") == true })
            // S-079 한 번 찾은 결과는 저장해 두고, 다시 열면 그 뒤에 받은 메일만 찾는다. 새로 고침은 처음부터.
            let firstCount = model.messages.count
            let firstScan = model.demoService?.collectLog.last
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(1))
            model.selectedFolderID = smartBox.id
            try? await Task.sleep(for: .seconds(1.5))
            check("S-079 처음에는 모든 메일에서 찾는다", firstScan == .some(nil))
            check("S-079 다시 열면 지난번 뒤에 받은 메일만 찾고 결과는 그대로다",
                  (model.demoService?.collectLog.last ?? nil) != nil && model.messages.count == firstCount)
            await model.refresh(rescanSmart: true)
            try? await Task.sleep(for: .seconds(1))
            check("S-079 새로 고침을 누르면 처음부터 다시 찾는다",
                  model.demoService?.collectLog.last == .some(nil) && model.messages.count == firstCount)
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(1))
            model.mailboxes.removeSmart(id: smartBox.id)

            // S-075 Outlook과 같은 규칙: 조건·예외·동작 여러 개, 편집, 차례, 지금 실행 (설정 > 규칙이 쓰는 함수 그대로)
            if let account = model.ruleAccount(nil) {
                var form = RuleForm(name: "견적 정리")
                form.conditions = [RuleCondition(kind: .subjectContains, text: "견적"), RuleCondition(kind: .sentToMe)]
                form.exceptions = [RuleCondition(kind: .importance, choice: "low")]
                form.actions = [RuleAction(kind: .assignCategories, text: "견적"), RuleAction(kind: .markImportance, choice: "high")]
                let start = (try? await model.rules(of: account)) ?? []
                let made = try? await model.saveRule(form, replacing: nil, in: account, existing: start)
                var list = (try? await model.rules(of: account)) ?? []
                check("S-075 조건·예외·동작이 여러 개인 규칙을 만든다", made.map { m in
                    list.contains { $0.id == m.id && $0.exceptions?.importance == "low" && $0.conditions?.sentToMe == true
                        && $0.actions?.assignCategories == ["견적"] && $0.actions?.markImportance == "high" }
                } ?? false)
                if let made {
                    var renamed = RuleForm(rule: made)
                    renamed.name = "견적 메일 정리"
                    let same = try? await model.saveRule(renamed, replacing: made, in: account, existing: list)
                    list = (try? await model.rules(of: account)) ?? []
                    check("S-075 이름만 바꾸면 같은 규칙을 고친다",
                          same?.id == made.id && list.first { $0.id == made.id }?.displayName == "견적 메일 정리")
                    var changed = RuleForm(rule: list.first { $0.id == made.id } ?? made)
                    changed.conditions.append(RuleCondition(kind: .hasAttachments))
                    let replaced = try? await model.saveRule(changed, replacing: list.first { $0.id == made.id }, in: account, existing: list)
                    list = (try? await model.rules(of: account)) ?? []
                    let now = list.first { $0.id == replaced?.id }
                    check("S-075 조건을 바꾸면 같은 차례의 새 규칙으로 바뀐다",
                          !list.contains { $0.id == made.id } && now?.sequence == made.sequence
                              && now?.conditions?.hasAttachments == true && now?.displayName == "견적 메일 정리")
                    let other = try? await model.saveRule(RuleForm(name: "뉴스레터", conditions: [RuleCondition(kind: .senderContains, text: "news")],
                                                                   actions: [RuleAction(kind: .markAsRead)]),
                                                          replacing: nil, in: account, existing: list)
                    list = (try? await model.rules(of: account)) ?? []
                    if let other, let moved = try? await model.moveRule(other, by: -1, in: list, account: account) {
                        let server = (try? await model.rules(of: account)) ?? []
                        check("S-075 규칙을 위로 옮기면 서버 차례도 바뀐다",
                              moved.map(\.id) == server.map(\.id) && server.last?.id == replaced?.id
                                  && server.map { $0.sequence ?? 0 } == Array(1...server.count))
                    } else {
                        check("S-075 규칙을 위로 옮긴다", false)
                    }
                    for r in (try? await model.rules(of: account)) ?? [] where r.id == other?.id || r.id == replaced?.id {
                        try? await account.service.deleteRule(id: r.id)
                    }
                }

                // 지금 실행: 받은 편지함의 "견적" 메일에 범주와 중요도를 붙이고, 전달은 하지 않는다
                let original = (try? await account.service.messages(folderID: "inbox", search: nil).messages) ?? []
                let run = RuleForm(conditions: [RuleCondition(kind: .subjectContains, text: "견적")],
                                   actions: [RuleAction(kind: .assignCategories, text: "규칙 시험"),
                                             RuleAction(kind: .markImportance, choice: "high"),
                                             RuleAction(kind: .forwardTo, text: "someone@example.com")]).rule(sequence: 99)
                let expected = original.filter { $0.subject?.contains("견적") == true }.map(\.id)
                let sentBefore = demo.sent.count
                let report = try? await model.runRuleNow(run, account: account, folderID: "inbox") { _ in }
                let after = (try? await account.service.messages(folderID: "inbox", search: nil).messages) ?? []
                let touched = after.filter { $0.categories?.contains("규칙 시험") == true }
                check("S-075 지금 실행은 맞는 메일에만 동작을 적용하고 전달은 하지 않는다",
                      !expected.isEmpty && report?.applied == expected.count && Set(touched.map(\.id)) == Set(expected)
                          && touched.allSatisfy { $0.importance == "high" } && report?.skippedSending == true
                          && demo.sent.count == sentBefore)
                for m in original where expected.contains(m.id) {
                    try? await account.service.setCategories(id: m.id, categories: m.categories ?? [])
                    try? await account.service.setImportance(id: m.id, importance: m.importance ?? "normal")
                }
                var unsupportedError = false
                do {
                    _ = try await model.runRuleNow(RuleForm(conditions: [RuleCondition(kind: .sensitivity)],
                                                            actions: [RuleAction(kind: .delete)]).rule(sequence: 1),
                                                   account: account, folderID: "inbox") { _ in }
                } catch RuleRunError.unsupported(let kinds) {
                    unsupportedError = kinds == [.sensitivity]
                } catch {}
                check("S-075 서버만 아는 조건(민감도)은 지금 실행하지 않는다", unsupportedError)

                // 메시지 > 규칙 만들기: 보낸 사람 조건으로 설정 > 규칙을 연다
                if let m = original.first {
                    model.seedRule(from: m)
                    check("S-075 메일에서 규칙 만들기는 보낸 사람 조건으로 시작한다",
                          model.settingsTab == .rules && model.ruleSeed?.form.conditions.first?.text == m.from?.emailAddress.address)
                    model.ruleSeed = nil
                }
            } else {
                check("S-075 규칙을 둘 Exchange 계정이 있다", false)
            }
            let away = AutomaticReplies.make(on: true, start: Date(), end: Date().addingTimeInterval(86_400), audience: "contactsOnly",
                                             internalText: "휴가 중입니다.", externalText: "I am away.")
            try? await model.service.setAutomaticReplies(away)
            let readBack = try? await model.service.automaticReplies()
            check("S-040 자동 응답을 저장하고 다시 읽는다",
                  readBack?.status == "scheduled" && AutomaticReplies.plain(readBack?.internalReplyMessage) == "휴가 중입니다."
                      && readBack?.externalAudience == "contactsOnly")

            // M14: 별도 창 (S-043). 창이 쓰는 리더와 모델 동작을 그대로 부른다.
            // 본문이 있는 보통 메일로 (S-024가 만든 시험용 새 메일 n…은 본문이 없다)
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.5))
            if let first = model.messages.first(where: { !$0.isMeetingRequest && !$0.id.hasPrefix("n") }) {
                await open(first.id)
                check("S-043 받은 메일은 메시지 창으로 연다", model.openTarget() == .message(model.displayedMessageID ?? ""))
                let reader = MessageReader(messageID: first.id)
                await reader.load(using: model)
                check("S-043 창은 메일 한 통을 따로 읽는다", reader.message?.id == first.id && reader.body != nil && reader.failure == nil,
                      "\(first.id) \(reader.message?.id ?? "nil") body=\(reader.body != nil) \(reader.failure ?? "")")
                check("S-043 창에서 답장하면 제목에 RE:가 붙는다",
                      reader.draft(.reply, model: model)?.subject.hasPrefix("RE:") == true)
                let wasFlagged = reader.message?.isFlagged ?? false
                await reader.toggleFlag(model: model)
                check("S-043 창에서 깃발을 달면 목록에도 보인다",
                      reader.message?.isFlagged == !wasFlagged
                          && model.messages.first { $0.id == first.id }?.isFlagged == !wasFlagged)
                await reader.toggleFlag(model: model)
            } else {
                check("S-043 받은 편지함에 고를 메일이 있다", false, model.messages.map(\.id).joined(separator: ","))
            }
            let sentPage = try? await model.service.messages(folderID: "sentitems", search: nil)
            if let sent = sentPage?.messages.first {
                // 지금 보는 폴더(받은 편지함) 밖의 메일도 창에서 보관할 수 있다.
                let reader = MessageReader(messageID: sent.id)
                await reader.load(using: model)
                await reader.move(to: "archive", undoName: "보관", model: model)
                let archived = (try? await model.service.messages(folderID: "archive", search: nil))?.messages ?? []
                check("S-043 창에서 보관하면 보관함으로 가고 창이 닫힌다",
                      reader.closed && archived.contains { $0.subject == sent.subject })
            } else {
                check("S-043 데모 보낸 편지함에 메일이 있다", false)
            }
            let gone = MessageReader(messageID: "no-such-message")
            await gone.load(using: model)
            check("S-043 없는 메일은 창에 이유를 보인다", gone.message == nil && gone.failure != nil)
            model.selectedFolderID = "drafts"
            try? await Task.sleep(for: .seconds(0.5))
            if let draft = model.messages.first {
                await open(draft.id)
                await model.loadDetail()
                if case .compose = model.openTarget() { check("S-043 초안은 작성 창에서 이어서 쓴다", true) }
                else { check("S-043 초안은 작성 창에서 이어서 쓴다", false) }
            }

            // M15: VIP (S-045), 스마트 메일상자 (S-046)
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.6))
            if let m = model.messages.first(where: { $0.from?.emailAddress.address != nil }),
               let address = m.from?.emailAddress.address {
                model.removeVIP(address: address)
                model.editVIP(for: m)
                check("S-045 VIP로 지정하면 편집기가 그 사람으로 열린다", model.editingVIP?.address == address)
                var vip = model.editingVIP ?? VIP(address: address, name: "")
                vip.name = "중요한 분"
                vip.symbol = "crown.fill"
                model.saveVIP(vip)
                check("S-045 VIP는 이름·아이콘과 함께 저장된다",
                      model.mailboxes.vip(for: m)?.symbol == "crown.fill" && model.editingVIP == nil)
                let reloaded = MailboxStore(url: Store.directory.appending(path: "mailboxes.json"))
                check("S-045 VIP는 앱을 다시 열어도 남는다", reloaded.vip(address: address)?.name == "중요한 분")
                model.selectedFolderID = VirtualMailbox.id(forVIP: address)
                try? await Task.sleep(for: .seconds(0.6))
                check("S-045 VIP 메일상자에는 그 사람이 보낸 메일만",
                      !model.messages.isEmpty
                          && model.messages.allSatisfy { $0.from?.emailAddress.address?.lowercased() == address.lowercased() })
                check("S-045 목록 제목은 VIP 표시 이름", model.listTitle == "중요한 분")
                model.selectedFolderID = VirtualMailbox.allVIPsID
                try? await Task.sleep(for: .seconds(0.6))
                check("S-045 모든 VIP 상자에 VIP 메일이 모인다", !model.messages.isEmpty)
                model.removeVIP(address: address)
                check("S-045 VIP에서 빼면 사라진다", model.mailboxes.vip(for: m) == nil)
            } else {
                check("S-045 받은 편지함에 보낸 사람이 있는 메일", false)
            }

            let unreadAttach = SmartMailbox(name: "안 읽은 첨부", symbol: "paperclip", matchAll: true,
                                            conditions: [.init(field: .unread), .init(field: .attachments)])
            model.saveSmart(unreadAttach)
            try? await Task.sleep(for: .seconds(0.6))
            check("S-046 만들면 사이드바에 생기고 골라진다",
                  model.selectedFolderID == unreadAttach.id && model.mailboxes.smart.contains { $0.id == unreadAttach.id })
            check("S-046 모두 만족이면 모든 조건에 맞는 메일만",
                  model.messages.allSatisfy { $0.isUnread && $0.hasAttachments == true })
            let strictCount = model.messages.count
            var either = unreadAttach
            either.matchAll = false
            model.saveSmart(either)
            try? await Task.sleep(for: .seconds(0.6))
            check("S-046 하나라도 만족이면 더 넓게 모인다",
                  model.messages.count >= strictCount && !model.messages.isEmpty
                      && model.messages.allSatisfy { $0.isUnread || $0.hasAttachments == true })
            // 스마트 메일상자·VIP는 마지막 결과를 저장해 두었다가 다음에 누르면 바로 보인다
            try? await Task.sleep(for: .seconds(0.4))
            let rememberedSmart = model.cachedService?.cache?.list(folderID: unreadAttach.id)
            check("성능: 스마트 메일상자의 마지막 결과를 저장해 둔다 (다음에 바로 보이게)",
                  rememberedSmart != nil && rememberedSmart?.messages.isEmpty == false)
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.3))
            model.selectedFolderID = unreadAttach.id
            try? await Task.sleep(for: .milliseconds(30))
            check("성능: 스마트 메일상자를 다시 누르면 서버 응답 전에 저장된 결과가 보인다 (비어 있지 않다)",
                  !model.messages.isEmpty)
            try? await Task.sleep(for: .seconds(0.5))
            let sentBox = SmartMailbox(name: "보낸 메일", conditions: [.init(field: .folder, value: "sentitems")])
            model.saveSmart(sentBox)
            try? await Task.sleep(for: .seconds(0.6))
            check("S-046 폴더 조건은 그 폴더의 메일만",
                  !model.messages.isEmpty && model.messages.allSatisfy { $0.parentFolderId == "sentitems" })
            model.removeSmart(id: sentBox.id)
            model.removeSmart(id: unreadAttach.id)
            try? await Task.sleep(for: .seconds(0.3))
            check("S-046 지우면 사이드바에서 빠지고 받은 편지함으로 돌아간다",
                  model.mailboxes.smart.isEmpty && model.selectedFolderID == "inbox")

            // 설정 > 정크 메일 > 차단됨 (앱 목록 + Exchange 서버 규칙, 1.0.6)
            await model.loadBlocked()
            await model.block(address: "spam@junk.example")
            let rulesAfterBlock = (try? await model.service.rules()) ?? []
            check("차단: 보낸 사람을 막으면 서버 규칙이 생긴다",
                  model.blockedAddresses == ["spam@junk.example"] && model.blockMode == .keep
                      && rulesAfterBlock.contains(where: BlockedSenders.isBlockRule))
            if let account = model.ruleAccount(nil) {
                let shown = (try? await model.rules(of: account)) ?? []
                check("S-076 차단 규칙은 설정 > 규칙 목록에 보이지 않는다 (정크 메일 > 차단됨이 관리)",
                      !shown.contains(where: BlockedSenders.isBlockRule))
            }
            await model.saveBlocked(addresses: model.blockedAddresses, mode: .trash, enabled: true)
            check("차단: 지운 편지함으로 옮기는 방식", model.blockedRule?.actions?.delete == true)
            await model.changeBlockList { $0.enabled = false }
            check("차단: 필터링을 끄면 서버 규칙도 꺼진다",
                  model.blockedRule?.isEnabled == false && !model.isBlocked(MailMessage(
                      id: "b1", subject: nil, from: Recipient(name: nil, address: "spam@junk.example"), receivedDateTime: nil)))
            await model.changeBlockList { $0.enabled = true }
            await model.block(address: "@ads.example")
            check("차단: 도메인 항목은 그 도메인의 모든 주소에 걸리고 규칙에도 들어간다",
                  model.isBlocked(MailMessage(id: "b2", subject: nil, from: Recipient(name: nil, address: "x@mail.ads.example"),
                                              receivedDateTime: nil))
                      && BlockedSenders.addresses(in: model.blockedRule) == ["spam@junk.example", "@ads.example"])
            await model.unblock(address: "someone@ads.example")
            check("차단: 도메인에 걸린 주소를 풀면 그 도메인 항목도 빠진다", model.blockedAddresses == ["spam@junk.example"])
            model.blockedRules = [:]
            model.blockRuleKnown = []
            await model.syncBlockRulesIfNeeded()
            check("차단: 앱 목록이 기준이고, 서버 규칙을 다시 읽어 맞춘다",
                  model.blockedAddresses == ["spam@junk.example"] && model.blockedRule?.actions?.delete == true)
            await model.unblock(address: "spam@junk.example")
            let rulesAfterUnblock = (try? await model.service.rules()) ?? []
            check("차단: 모두 풀면 규칙도 지운다",
                  model.blockedRule == nil && !rulesAfterUnblock.contains(where: BlockedSenders.isBlockRule))

            // Apple 연락처의 차단 목록 (읽기만): 함께 거르고 서버 규칙에도 넣는다, 앱에서는 풀 수 없다
            let appleMail = MailMessage(id: "b3", subject: nil, from: Recipient(name: nil, address: "caller@apple.example"),
                                        receivedDateTime: nil)
            model.blockList.apple = ["caller@apple.example"]
            await model.syncBlockRules()
            check("차단: Apple 연락처의 차단 주소도 걸리고 서버 규칙에 들어간다",
                  model.isBlocked(appleMail) && model.blockedAddresses.isEmpty
                      && BlockedSenders.addresses(in: model.blockedRule) == ["caller@apple.example"])
            await model.unblock(address: "caller@apple.example")
            check("차단: Apple 항목은 앱에서 풀리지 않는다",
                  model.isBlocked(appleMail) && model.blockList.onlyApple("caller@apple.example"))
            await model.changeBlockList { $0.useApple = false }
            check("차단: Apple 목록을 끄면 걸리지 않고 서버 규칙도 지운다",
                  !model.isBlocked(appleMail) && model.blockedRule == nil)
            model.blockList = BlockList()
            await model.syncBlockRules()

            // 깃발 색 (맥 Mail처럼 일곱 가지, 이 Mac에 저장)
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.6))
            if let m = model.messages.first(where: { !$0.isFlagged }) {
                await open(m.id)
                await model.setFlagColorSelected(.blue)
                let flagged = model.messages.first { $0.id == m.id }
                check("깃발 색: 파란 깃발을 달면 서버에 깃발, 색은 파랑",
                      flagged?.isFlagged == true && flagged.flatMap { model.flagColor(for: $0) } == .blue)
                check("깃발 색: 사이드바에 쓰는 색이 생긴다", model.usedFlagColors.contains(.blue))
                model.selectedFolderID = VirtualMailbox.id(for: .blue)
                try? await Task.sleep(for: .seconds(0.6))
                check("깃발 색: 파란 깃발 상자에 그 메일이 있다", model.messages.contains { $0.subject == m.subject })
                model.selectedFolderID = "inbox"
                try? await Task.sleep(for: .seconds(0.6))
                await open(m.id)
                await model.toggleFlagSelected()
                check("깃발 색: 깃발을 떼면 색도 지운다", model.flagColors[FlagColor.key(for: m)] == nil)
            }

            // M18: 개별 발송 (간격은 셀프 테스트에서 바로 넘긴다)
            if let demo = model.demoService {
                let sentBefore = demo.sent.count
                let tpl = model.merge.addTemplate(name: "시험 템플릿")
                var filled = tpl
                filled.subject = "{{이름}}님께 안내"
                filled.html = "<p>{{이름}}님({{회사}}) 안녕하세요.</p>"
                model.merge.save(filled)
                var group = model.merge.addGroup(name: "시험 그룹")
                group.members = MailMerge.members(fromCSV: "이름,이메일,회사\n가,a@ex.com,에이\n나,b@ex.com,비\n가2,A@ex.com,중복\n").members
                model.merge.save(group)
                let sender = model.mergeSender
                sender.sleeper = { _ in }
                sender.start(template: filled, group: group, options: MergeSender.Options(), app: model)
                for _ in 0..<50 where sender.isActive { try? await Task.sleep(for: .seconds(0.1)) }
                let sent = demo.sent.dropFirst(sentBefore).map { String(decoding: $0, as: UTF8.self) }
                check("M18 그룹의 사람마다 한 통씩 (겹친 주소는 한 번)", sender.status == .finished && sent.count == 2)
                check("M18 받는 사람 칸에는 그 사람만", sent.allSatisfy { $0.components(separatedBy: "@ex.com").count == 2 })
                // 본문은 base64로 나가므로 MIME을 풀어서 본다
                let bodies = demo.sent.dropFirst(sentBefore).map { MailArchive.parse($0).html ?? "" }
                check("M18 자리표시자가 사람마다 채워진다", bodies.contains { $0.contains("에이") } && bodies.contains { $0.contains("비") },
                      bodies.map { String($0.prefix(80)) }.joined(separator: " | "))
                check("M18 구독 취소 헤더", sent.allSatisfy { $0.contains("List-Unsubscribe:") })
                sender.clear()
                model.merge.removeTemplate(filled.id)
                model.merge.removeGroup(group.id)
            }

            // M17: 맥 Mail 메뉴
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.6))
            if let m = model.messages.first(where: { !$0.isMeetingRequest && !$0.id.hasPrefix("n") }) {
                await open(m.id)
                let again = model.sendAgainDraft()
                check("M17 다시 보내기는 원본을 지우지 않는 새 메일", again != nil && again?.draftMessageID == nil
                          && again?.subject == (m.subject ?? ""))
                let asFile = model.forwardAsAttachmentDraft()
                check("M17 첨부 파일로 전달은 원본을 .eml로 붙인다",
                      asFile?.attachMessageFrom == m.id && asFile?.subject.hasPrefix("FW:") == true)
                let raw = (try? await model.service.mimeContent(id: m.id)).map { String(decoding: $0, as: UTF8.self) } ?? ""
                check("M17 원본 보기는 헤더가 있는 MIME", raw.contains("Subject:") && raw.contains("From:"))
                // 1.0.1: 메일 원본(.eml)을 이 앱의 창에서 열고 답장·전달·새 메시지로 편집한다
                if let mime = try? await model.service.mimeContent(id: m.id) {
                    let emlURL = Store.directory.appending(path: "selftest-open.eml")
                    try? mime.write(to: emlURL)
                    let doc = EMLDocument(url: emlURL)
                    await doc.load()
                    check("1.0.1 .eml 파일을 열면 제목과 보낸 사람을 읽는다",
                          doc.mail?.subject == (m.subject ?? "") && doc.mail?.from.isEmpty == false,
                          doc.failure ?? "")
                    let reply = doc.draft(.reply, model: model)
                    let sender = m.from?.emailAddress.address ?? ""
                    check("1.0.1 .eml 답장은 보낸 사람에게, 답장 제목과 인용",
                          reply?.to.lowercased().contains(sender.lowercased()) == true
                          && reply?.subject == ReplyBuilder.subject(for: .reply, original: m.subject ?? "")
                          && reply?.quoteHTML.contains("data-quote=\"reply\"") == true,
                          "to=\(reply?.to ?? "nil")")
                    let fwd = doc.draft(.forward, model: model)
                    check("1.0.1 .eml 전달은 받는 사람이 비고 원문을 인용한다 (서버에서 첨부를 찾지 않는다)",
                          fwd?.to.isEmpty == true && fwd?.quoteHTML.contains("data-quote=\"forward\"") == true
                          && fwd?.forwardAttachmentsFrom == nil)
                    let asNew = doc.draft(.new, model: model)
                    check("1.0.1 .eml 새 메시지로 편집은 제목과 본문을 옮긴다",
                          asNew?.subject == (m.subject ?? "") && asNew?.bodyHTML?.isEmpty == false && asNew?.quoteHTML.isEmpty == true)
                    check("1.0.1 첨부된 메일(.eml, message/rfc822)은 이 앱에서 연다",
                          EMLMessage.isMail(name: "회의.eml", contentType: nil)
                          && EMLMessage.isMail(name: "전달된 메일", contentType: "message/rfc822")
                          && !EMLMessage.isMail(name: "견적.pdf", contentType: "application/pdf"))
                }
                await model.setImportanceSelected("high")
                check("M17 우선 순위를 높음으로", model.messages.first { $0.id == m.id }?.importance == "high")
                await model.setImportanceSelected("normal")
                // 알림 끄기는 대화 단위: 견적 대화(S-025가 보관 폴더로 옮겼다)로 한다
                model.selectedFolderID = "archive"
                try? await Task.sleep(for: .seconds(0.6))
                if let conv = model.messages.first(where: { $0.conversationId != nil }) {
                    await open(conv.id)
                    model.toggleMuteSelected()
                    check("M17 알림 비활성화", model.selectionIsMuted,
                          "selected=\(model.selectedIDs) conv=\(conv.conversationId ?? "nil") muted=\(model.mutedConversations.count)")
                    model.toggleMuteSelected()
                    check("M17 알림 활성화", !model.selectionIsMuted)
                } else {
                    check("M17 알림 비활성화", false, "보관 폴더에 대화가 있는 메일이 없다")
                }
                model.selectedFolderID = "inbox"
                try? await Task.sleep(for: .seconds(0.6))
                await open(m.id)
                let archiveBefore = (try? await model.service.messages(folderID: "archive", search: nil))?.messages.count ?? 0
                await model.copySelected(to: "archive")
                let archiveAfter = (try? await model.service.messages(folderID: "archive", search: nil))?.messages.count ?? 0
                check("M17 다음으로 복사는 원본을 남기고 복사본을 만든다",
                      archiveAfter == archiveBefore + 1 && model.messages.contains { $0.id == m.id })
                await model.moveSelected(to: "projects", undoManager: nil, undoName: "이동")
                check("M17 옮긴 폴더를 기억한다 (다시 이동)", model.lastMoveTarget?.id == "projects")
            } else {
                check("M17 받은 편지함에 고를 메일이 있다", false, model.messages.map(\.id).joined(separator: ","))
            }
            // S-073: 메일상자 오른쪽 클릭 메뉴
            if let inbox = model.folders.first(where: { $0.kind == "inbox" }) {
                model.mailboxes.addFavorite(inbox.id)
                let reread = MailboxStore(url: Store.directory.appending(path: "mailboxes.json"))
                check("S-073 즐겨찾기에 추가하면 사이드바에 보이고 저장된다",
                      model.favoriteFolders.map(\.id) == [inbox.id] && reread.favorites == [inbox.id])
                model.toggleFavorite(inbox)
                check("S-073 즐겨찾기에서 제거", model.favoriteFolders.isEmpty && !model.mailboxes.isFavorite(inbox.id))

                let mboxURL = FileManager.default.temporaryDirectory.appending(path: "selftest-export.mbox")
                let inboxCount = (try? await model.service.messages(folderID: inbox.id, search: nil))?.messages.count ?? -1
                let exported = await model.exportFolder(inbox, to: mboxURL)
                let mbox = (try? Data(contentsOf: mboxURL)) ?? Data()
                check("S-073 메일상자 내보내기는 모든 메일을 .mbox로 저장한다",
                      exported == inboxCount && inboxCount > 0 && mbox.starts(with: Data("From ".utf8))
                          && MailArchive.split(mbox).count == inboxCount,
                      "\(exported ?? -1) / \(inboxCount)")
                try? FileManager.default.removeItem(at: mboxURL)

                model.selectedFolderID = "archive"
                try? await Task.sleep(for: .seconds(0.4))
                var unreadOnly = MailFilter()
                unreadOnly.unread = true
                await model.markAllReadInFolder(inbox.id)
                let inboxUnread = (try? await model.service.messages(folderID: inbox.id, search: nil, filter: unreadOnly,
                                                                     oldestFirst: false))?.messages.filter(\.isUnread).count ?? -1
                check("S-073 고르지 않은 메일상자도 모두 읽음으로 표시한다",
                      inboxUnread == 0 && model.selectedFolderID == "archive")
                if let account = model.account(ofFolder: inbox) {
                    // S-074: 계정 정보 창 (메일상자마다 메시지 수와 크기)
                    model.showAccountInfo(account)
                    check("S-074 계정 정보 가져오기는 그 계정의 정보 창을 연다", model.accountInfo?.id == account.id)
                    model.accountInfo = nil
                    let sizes = await model.folderSizes(of: account)
                    let inboxMessages = (try? await model.service.messages(folderID: inbox.id, search: nil))?.messages.count ?? 0
                    check("S-074 메일상자마다 크기를 센다 (메일이 있으면 0보다 크다)",
                          (sizes[inbox.id] ?? 0) > 0 && inboxMessages > 0
                              && sizes.count == (model.accountFolders[account.id] ?? []).count,
                          "\(sizes)")
                    await model.syncAccount(account)
                    check("S-073 계정 동기화 뒤에도 폴더가 그대로 있다", !(model.accountFolders[account.id] ?? []).isEmpty)
                }
            }
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.6))
            await model.markAllReadInFolder()
            check("M17 모든 메시지를 읽음으로 표시", !model.messages.contains(where: \.isUnread))
            if let m = model.messages.first {
                await open(m.id)
                await model.toggleJunkSelected(undoManager: nil)
            }
            await model.emptyFolder(kind: "junkemail")
            let junkLeft = (try? await model.service.messages(folderID: "junkemail", search: nil))?.messages.count ?? -1
            check("M17 정크 메일 지우기", junkLeft == 0)
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.3))
            let mailboxOrder = model.sidebarOrder
            model.selectAdjacentMailbox(1)
            check("M17 다음 메일상자로 이동",
                  mailboxOrder.firstIndex(of: model.selectedFolderID ?? "") == (mailboxOrder.firstIndex(of: "inbox") ?? 0) + 1)
            model.selectAdjacentMailbox(-1)
            check("M17 이전 메일상자로 이동", model.selectedFolderID == "inbox")
            let base = SmartMailbox(name: "복제 시험", conditions: [.init(field: .unread)])
            model.saveSmart(base)
            model.duplicateSmart(id: base.id)
            check("M17 스마트 메일상자 복제", model.mailboxes.smart.contains { $0.name == "복제 시험 사본" && $0.id != base.id })
            for box in model.mailboxes.smart { model.removeSmart(id: box.id) }

            // 대화 수: 목록 줄의 수와 본문 위 대화 목록의 수가 같다
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.5))
            if AppModel.organizeByConversation, let row = model.conversations.first(where: { $0.count > 1 }) {
                model.selectedMessageID = row.latest.id
                try? await Task.sleep(for: .seconds(0.8))
                let shown = model.threadCounts[row.id] ?? row.count
                check("대화 수: 목록 줄의 수와 대화 목록의 수가 같다", model.thread.count == shown,
                      "목록 \(shown), 대화 \(model.thread.count)")
                check("대화에 지운 편지함·임시 보관함 메일은 넣지 않는다",
                      !model.thread.contains { ["deleteditems", "drafts"].contains($0.parentFolderId ?? "") })
                model.selectedMessageID = nil
            }

            // 성능: 연 메일은 기억하고, 다음 메일은 미리 받아 둔다
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.5))
            let speedOrder = model.navigationOrder
            if speedOrder.count >= 3 {
                model.selectedMessageID = speedOrder[0]
                try? await Task.sleep(for: .seconds(0.8))
                check("성능: 연 메일을 기억한다", model.detailCache.get(speedOrder[0]) != nil)
                check("성능: 다음 메일을 미리 받아 둔다", model.detailCache.get(speedOrder[1]) != nil)
                model.selectedMessageID = speedOrder[1]
                try? await Task.sleep(for: .seconds(0.05))
                check("성능: 미리 받은 메일은 바로 보인다", model.detail?.id == speedOrder[1])
                // 기억해 둔 메일로 돌아가면 기다림 없이(같은 순간에) 본문이 바뀐다
                model.selectedMessageID = speedOrder[0]
                check("깜빡임 없이: 기억해 둔 메일은 누르는 즉시 본문이 바뀐다", model.detail?.id == speedOrder[0])
                check("기억해 둔 메일은 불러오는 중 막대가 뜨지 않는다", !model.isLoadingDetail)
                model.selectedMessageID = nil
            }
            // 처음 누르는 메일(기억에 없다)은 이전 메일을 남기지 않고 목록 줄의 정보로 바로 보인다
            if speedOrder.count >= 3 {
                let fresh = speedOrder[2]
                model.detailCache.remove(fresh)
                model.selectedMessageID = speedOrder[0]
                try? await Task.sleep(for: .seconds(0.3))
                model.detailCache.remove(fresh)
                model.selectedMessageID = fresh
                check("성능: 처음 누른 메일은 본문이 오기 전에도 그 메일의 머리글이 보인다",
                      model.detail?.id == fresh || model.placeholderMessage?.id == fresh)
                try? await Task.sleep(for: .seconds(0.8))
                check("성능: 본문이 오면 자리표시가 사라진다", model.detail?.id == fresh && model.placeholderMessage == nil)
                model.selectedMessageID = nil
            }
            let revisionBefore = model.messagesRevision
            _ = model.conversations
            check("성능: 목록을 읽기만 하면 변경 횟수가 늘지 않는다", model.messagesRevision == revisionBefore)
            let firstGrouping = model.conversations
            let memoKey = model.conversationMemo?.key
            check("성능: 메일이 그대로면 대화 묶음을 다시 만들지 않는다",
                  memoKey != nil && model.conversations.map(\.id) == firstGrouping.map(\.id) && model.conversationMemo?.key == memoKey)

            // 본문 위 대화 목록 높이: 메뉴로 늘리고 줄이고, 범위 안에서만
            let savedHeight = UserDefaults.standard.object(forKey: Prefs.threadHeight)
            Prefs.adjustThreadHeight(by: 0)
            Prefs.adjustThreadHeight(by: Prefs.threadHeightStep)
            check("대화 목록 높이를 늘린다", UserDefaults.standard.double(forKey: Prefs.threadHeight) == Prefs.threadHeightDefault + Prefs.threadHeightStep)
            for _ in 0..<30 { Prefs.adjustThreadHeight(by: -Prefs.threadHeightStep) }
            check("대화 목록 높이는 너무 작아지지 않는다", UserDefaults.standard.double(forKey: Prefs.threadHeight) == 64)
            Prefs.adjustThreadHeight(by: 0)
            check("기본 높이로", UserDefaults.standard.double(forKey: Prefs.threadHeight) == Prefs.threadHeightDefault)
            if let savedHeight { UserDefaults.standard.set(savedHeight, forKey: Prefs.threadHeight) }
            else { UserDefaults.standard.removeObject(forKey: Prefs.threadHeight) }

            // 데이터 폴더 이름: 예전 ExchangeMail 폴더를 FAKUKUMail로 옮긴다 (내용 그대로)
            let renameBase = Store.directory.appending(path: "rename-test", directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: renameBase)
            let oldData = renameBase.appending(path: "ExchangeMail/signatures.json")
            try? FileManager.default.createDirectory(at: oldData.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("[]".utf8).write(to: oldData)
            let moved = Store.migrated(in: renameBase)
            check("데이터 폴더를 FAKUKUMail로 옮긴다 (예전 내용 그대로)",
                  moved.lastPathComponent == "FAKUKUMail"
                  && FileManager.default.fileExists(atPath: moved.appending(path: "signatures.json").path)
                  && !FileManager.default.fileExists(atPath: renameBase.appending(path: "ExchangeMail").path))
            check("이미 옮겼으면 그대로", Store.migrated(in: renameBase) == moved)
            check("실행 파일 이름은 FAKUKUMail",
                  Bundle.main.object(forInfoDictionaryKey: "CFBundleExecutable") as? String == "FAKUKUMail")
            try? FileManager.default.removeItem(at: renameBase)

            // S-054: 시스템 언어에 따라 한국어·영어 (셀프 테스트는 한국어로 돈다)
            check("S-054 한국어 시스템에서는 화면 글자가 한국어", AppLanguage.isKorean && L("메일상자") == "메일상자")
            let english = Bundle.main.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: "en")
                .flatMap { NSDictionary(contentsOfFile: $0) as? [String: String] } ?? [:]
            check("S-054 영어 표가 앱에 들어 있다", english["메일상자"] == "Mailbox" && english["@language"] == "en",
                  "\(english.count)개")
            check("S-054 끼워 넣는 값의 키 규칙 (%@)",
                  english["메시지 %@개, 읽지 않음 %@개"] == "%@ messages, %@ unread"
                  && String(format: english["메시지 %@개, 읽지 않음 %@개"] ?? "", "3" as NSString, "1" as NSString) == "3 messages, 1 unread")
            let languages = Bundle.main.localizations
            check("S-054 앱이 한국어와 영어를 알린다 (메뉴 막대의 시스템 항목도 따라간다)",
                  languages.contains("ko") && languages.contains("en"), languages.joined(separator: ","))

            // S-053: 메일상자 내보내기 → 메일 파일 열기
            if let inbox = model.folders.first(where: { $0.kind == "inbox" }) {
                let file = Store.directory.appending(path: "selftest-export.mbox")
                var expected: [String] = []
                if var page = try? await model.service.messages(folderID: inbox.id, search: nil) {
                    expected += page.messages.map { $0.subject ?? "" }
                    while let next = page.nextLink, let more = try? await model.service.nextPage(next) {
                        page = more
                        expected += page.messages.map { $0.subject ?? "" }
                    }
                }
                let exported = await model.exportMailbox(inbox, to: file)
                let archived = (try? ArchiveFile.load(file)) ?? []
                check("S-053 받은 편지함의 모든 메일을 mbox로 내보낸다",
                      exported?.saved == expected.count && exported?.failed == 0 && archived.count == expected.count,
                      "내보냄 \(exported?.saved ?? -1), 읽음 \(archived.count), 폴더 \(expected.count)")
                check("S-053 메일 파일의 제목이 서버와 같다 (한글 포함)",
                      Set(archived.map(\.subject)) == Set(expected))
                check("S-053 메일 파일의 본문과 날짜를 읽는다",
                      archived.allSatisfy { $0.html != nil && $0.date != nil })
                let partial = Store.directory.appending(path: ".selftest-export.mbox.part")
                check("S-053 작업용 반쪽 파일이 남지 않는다", !FileManager.default.fileExists(atPath: partial.path))
                try? await Task.sleep(for: .seconds(0.1))   // 메뉴 상태는 다음 차례에 발행된다
                check("S-053 내보내기가 끝나면 메뉴가 다시 내보내기로", !model.archiveExporting && !MenuState.shared.snapshot.exporting)

                // S-055: 내보낸 파일을 나의 Mac에 가져와 앱 안에 보관한다
                let imported = await model.importLocalMailbox(from: file)
                check("S-055 가져오면 나의 Mac에 상자가 생기고 고른다",
                      imported != nil && model.selectedLocalBox?.id == imported?.id && imported?.count == archived.count)
                try? await Task.sleep(for: .seconds(0.5))
                check("S-055 고른 상자의 메일을 이 Mac의 파일에서 읽는다",
                      model.localBoxes.mails.count == archived.count && model.localBoxes.selectedMail != nil
                      && model.messages.isEmpty, "\(model.localBoxes.mails.count)통")
                check("S-055 서버 폴더 메뉴는 끄고 내보내기·이름 변경은 켠다",
                      !MenuState.shared.snapshot.inServerFolder && MenuState.shared.snapshot.localSelected
                      && MenuState.shared.snapshot.folderEditable)
                check("S-055 가져올 때 목록 색인을 만들어 둔다 (열 때 파일 전체를 다시 읽지 않게)",
                      imported.map { FileManager.default.fileExists(atPath: model.localBoxes.summaryURL($0.id).path) } == true)
                let reopened = LocalMailboxStore(directory: model.localBoxes.directory)
                check("S-055 앱을 다시 켜도 남는다 (목록과 파일)",
                      reopened.boxes.contains { $0.id == imported?.id }
                      && imported.map { FileManager.default.fileExists(atPath: reopened.fileURL($0).path) } == true)
                let firstSubject = archived.first?.subject ?? ""
                check("S-055 상자 안에서 검색 (제목)", !firstSubject.isEmpty
                      && model.localBoxes.filtered(firstSubject).contains { $0.subject == firstSubject })
                check("S-055 없는 말은 0통", model.localBoxes.filtered("없는낱말xyz").isEmpty)
                // 모든 폴더 검색: 서버 폴더에서 찾아도 나의 Mac에 메일이 함께 나온다
                if let imported, !firstSubject.isEmpty {
                    model.selectedFolderID = "inbox"
                    try? await Task.sleep(for: .seconds(0.3))
                    model.searchScope = .all
                    model.searchText = firstSubject
                    await model.loadMessages()
                    let hit = model.localHits.first { $0.boxID == imported.id && $0.summary.subject == firstSubject }
                    check("S-055 모든 폴더 검색에 나의 Mac에 메일도 나온다", hit != nil, "\(model.localHits.count)통")
                    if let hit {
                        model.openLocalHit(hit)
                        try? await Task.sleep(for: .seconds(0.5))
                        check("S-055 결과를 누르면 그 상자의 그 메일을 연다 (검색어는 남는다)",
                              model.selectedLocalBox?.id == imported.id && model.localBoxes.selection == hit.summary.id
                              && model.searchText == firstSubject && model.localHits.isEmpty)
                    }
                    model.searchText = ""
                    model.searchScope = .folder
                }
                // 다른 상자를 갔다 와도 다시 읽지 않는다
                if let imported {
                    let second = await model.importLocalMailbox(from: file)
                    // 가져오면 그 상자를 잠시 뒤에 연다: 열린 뒤에 고른다 (먼저 고르면 앞 상자에 기억된다)
                    for _ in 0..<20 where model.localBoxes.openedID != second?.id || model.localBoxes.isLoading {
                        try? await Task.sleep(for: .seconds(0.1))
                    }
                    model.localBoxes.selection = model.localBoxes.mails.last?.id
                    let picked = model.localBoxes.selection
                    model.selectedFolderID = imported.sidebarID
                    try? await Task.sleep(for: .seconds(0.3))
                    check("S-055 전에 읽은 상자는 다시 읽지 않고 바로 보인다",
                          !model.localBoxes.isLoading && model.localBoxes.mails.count == archived.count)
                    if let second {
                        model.selectedFolderID = second.sidebarID
                        try? await Task.sleep(for: .seconds(0.3))
                        check("S-055 상자마다 고른 메일을 기억한다", model.localBoxes.selection == picked,
                              "\(model.localBoxes.selection.map(String.init(describing:)) ?? "nil") != \(picked.map(String.init(describing:)) ?? "nil")")
                        model.localBoxes.remove(second.id)
                    }
                    model.selectedFolderID = imported.sidebarID
                    try? await Task.sleep(for: .seconds(0.3))
                }
                if let imported {
                    model.localBoxes.rename(imported.id, to: "보관 2006")
                    check("S-055 이름 변경", model.localBoxes.boxes.first { $0.id == imported.id }?.name == "보관 2006")
                    let path = model.localBoxes.fileURL(imported).path
                    model.localBoxes.remove(imported.id)
                    check("S-055 지우면 목록과 파일이 없어진다",
                          !model.localBoxes.boxes.contains { $0.id == imported.id } && !FileManager.default.fileExists(atPath: path))
                }
                model.selectedFolderID = "inbox"
            }

            // 목록에서 쓸기 (설정 > 보기)
            check("쓸기: 기본은 왼쪽 끝까지 지우기, 그 뒤 보관·깃발 (오른쪽의 읽음은 빼고)",
                  SwipeAction.leftButtons(left: .delete, right: .read, more: true) == [.delete, .archive, .flag])
            check("쓸기: 왼쪽을 보관으로 바꾸면 보관이 맨 앞", SwipeAction.leftButtons(left: .archive, right: .read, more: true).first == .archive)
            check("쓸기: 다른 단추를 끄면 하나만, 없음이면 비어 있다",
                  SwipeAction.leftButtons(left: .flag, right: .read, more: false) == [.flag]
                  && SwipeAction.leftButtons(left: .none, right: .read, more: true).isEmpty)

            // S-057 Siri: 최근 메일 읽기, 지금 메일에 깃발 (실제 인텐트 실행)
            IntentModel.current = model
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.5))
            check("S-057 Siri '최근 메일 읽어 줘'가 오류 없이 답한다", (try? await ReadLatestMailIntent().perform()) != nil)
            check("S-057 Siri '읽지 않은 메일 읽어 줘'가 오류 없이 답한다", (try? await ReadUnreadMailIntent().perform()) != nil)
            if let target = model.messages.first(where: { !$0.isFlagged }) {
                await open(target.id)
                _ = try? await FlagCurrentMailIntent().perform()
                check("S-057 Siri '이 메일에 깃발 달아 줘'가 지금 메일에 깃발을 단다",
                      model.messages.first { $0.id == target.id }?.isFlagged == true)
                _ = await model.setFlag(id: target.id, flagged: false)
            }
            model.selectedMessageID = nil

            // 답장·전달: 원본 메일의 언어를 알아내 초안에 담는다 (입력 소스는 바꾸지 않는다: 시스템 설정을 건드리지 않게)
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.5))
            if let korean = model.messages.first(where: { m in (m.subject ?? "").unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } }) {
                await open(korean.id)
                check("입력 언어: 한국어 메일에 답장하면 초안에 ko가 담긴다", model.draft(.reply)?.inputLanguage == "ko")
                check("입력 언어: 전달에도 담긴다", model.draft(.forward)?.inputLanguage == "ko")
                check("입력 언어: 새 메시지에는 없다", model.draft(.new)?.inputLanguage == nil)
                model.selectedMessageID = nil
            }
            // 입력 소스 찾기 (조회만, 바꾸지 않는다). 이 Mac에 켜 둔 입력 소스에 따라 맞는 것이 나와야 한다.
            let enabledSources = InputSourceSwitcher.selectableSources()
            check("입력 언어: 영어 입력 소스는 늘 찾을 수 있다", InputSourceSwitcher.source(forLanguage: "en") != nil)
            for code in ["ko", "ja", "zh-Hans", "zh-Hant", "ru"] {
                let enabledHere = enabledSources.contains { InputSourceSwitcher.languages(of: $0).contains { $0 == code || $0.hasPrefix(code + "-") } }
                let found = InputSourceSwitcher.source(forLanguage: code)
                check("입력 언어: \(code) 입력 소스는 이 Mac에 켜져 있으면 고를 수 있는 것으로 찾는다 (켜져 있음: \(enabledHere))",
                      enabledHere == (found != nil),
                      "찾은 것 \(found.flatMap { InputSourceSwitcher.id(of: $0) } ?? "없음")")
            }
            do {
                // 본문 입력 칸이 초점을 받으면 앱에 알린다 (웹 편집기 → 앱)
                let rich = RichTextController()
                let web = rich.makeWebView()
                let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
                win.contentView = web
                win.orderBack(nil)
                var focused = 0
                rich.onFocus = { focused += 1 }
                try? await Task.sleep(for: .seconds(1))
                _ = try? await web.evaluateJavaScript("ed.focus()")
                try? await Task.sleep(for: .milliseconds(300))
                check("입력 언어: 본문 입력 칸이 초점을 받으면 앱이 알아챈다", focused >= 1, "횟수 \(focused)")
                win.orderOut(nil)
            }
            do {
                // 편집기 웹 프로세스가 꺼져도 본문이 남고 다시 입력된다 (꺼진 채로 두면 앱을 다시 켜야만 글자가 쳐졌다)
                let rich = RichTextController()
                let web = rich.makeWebView()
                let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
                win.contentView = web
                win.orderBack(nil)
                try? await Task.sleep(for: .seconds(1))
                rich.setHTML("<p>쓰던 글</p>")
                try? await Task.sleep(for: .milliseconds(300))
                // 실제로 꺼진 것처럼 웹 프로세스를 SIGKILL로 끈다 (WebKit의 종료 요청은 앱에 알리지 않는다)
                if let pid = (web.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 0 {
                    Darwin.kill(pid, SIGKILL)
                    try? await Task.sleep(for: .seconds(3))
                    // 결과를 기다리지 않는다: 편집기가 살아나지 못했으면 응답이 오지 않아 셀프 테스트가 멈춘다
                    Task { _ = try? await web.evaluateJavaScript("ed.focus();document.execCommand('insertText',false,'이어서')") }
                    try? await Task.sleep(for: .milliseconds(500))
                    check("편집기: 웹 프로세스가 꺼져도 본문이 남고 다시 입력된다",
                          rich.html.contains("쓰던 글") && rich.html.contains("이어서"), rich.html)
                }
                win.orderOut(nil)
            }

            // 서명 iCloud 동기화: 두 기기를 한 폴더로 흉내 낸다 (진짜 iCloud는 건드리지 않는다)
            do {
                let root = FileManager.default.temporaryDirectory.appending(path: "FAKUKUMail-sigsync-\(UUID().uuidString)", directoryHint: .isDirectory)
                let shared = root.appending(path: "icloud", directoryHint: .isDirectory)
                try? FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
                let macA = SignatureStore(url: root.appending(path: "a.json"))
                let macB = SignatureStore(url: root.appending(path: "b.json"))
                let syncA = SignatureCloudSync(store: macA, folder: shared, enabled: true)
                let syncB = SignatureCloudSync(store: macB, folder: shared, enabled: true)
                await syncA.start()
                await syncB.start()

                let work = macA.add(name: "회사")
                macA.update(id: work.id, html: "<p>회사 서명</p>")
                macA.setRule(.new, to: work.id)
                await syncA.syncNow()
                await syncB.syncNow()
                check("서명 동기화: 한 기기에서 만든 서명이 다른 기기에 나타난다", macB.signature(id: work.id)?.html == "<p>회사 서명</p>")
                check("서명 동기화: 기본 서명 규칙도 따라간다", macB.ruleSelection(.new) == work.id)
                check("서명 동기화: 맞추고 나면 상태가 '동기화됨'이다", { if case .synced = syncB.status { true } else { false } }())

                try? await Task.sleep(for: .milliseconds(30))
                macB.update(id: work.id, html: "<p>회사 서명 (고침)</p>")
                await syncB.syncNow()
                await syncA.syncNow()
                check("서명 동기화: 다른 기기에서 고친 내용이 돌아온다", macA.signature(id: work.id)?.html == "<p>회사 서명 (고침)</p>")

                // 양쪽이 서로 모르게 고치면 나중에 고친 것이 남고, 두 기기가 같아진다
                macA.update(id: work.id, html: "<p>A가 먼저</p>")
                try? await Task.sleep(for: .milliseconds(30))
                macB.update(id: work.id, html: "<p>B가 나중</p>")
                await syncA.syncNow()
                await syncB.syncNow()
                await syncA.syncNow()
                check("서명 동기화: 동시에 고치면 나중에 고친 것이 남고 두 기기가 같아진다",
                      macA.signature(id: work.id)?.html == "<p>B가 나중</p>" && macB.signature(id: work.id)?.html == "<p>B가 나중</p>")

                // 서로 다른 서명을 만들면 둘 다 남는다
                let personal = macB.add(name: "개인")
                let travel = macA.add(name: "출장")
                await syncA.syncNow()
                await syncB.syncNow()
                await syncA.syncNow()
                check("서명 동기화: 양쪽에서 만든 서명이 모두 남는다",
                      Set(macA.signatures.map(\.id)) == Set(macB.signatures.map(\.id)) && macA.signature(id: personal.id) != nil && macB.signature(id: travel.id) != nil)

                // 지우면 다른 기기에서도 지워지고 다시 살아나지 않는다
                macA.delete(id: personal.id)
                await syncA.syncNow()
                await syncB.syncNow()
                await syncA.syncNow()
                check("서명 동기화: 지운 서명은 다른 기기에서도 지워지고 되살아나지 않는다",
                      macB.signature(id: personal.id) == nil && macA.signature(id: personal.id) == nil)

                // 이미 서명이 있는 새 기기를 켜도 기존 서명이 지워지지 않는다
                let macC = SignatureStore(url: root.appending(path: "c.json"))
                let mine = macC.add(name: "새 기기에만 있던 서명")
                let syncC = SignatureCloudSync(store: macC, folder: shared, enabled: true)
                await syncC.start()
                check("서명 동기화: 이미 서명이 있는 기기를 켜면 합쳐진다 (내용을 잃지 않는다)",
                      macC.signature(id: mine.id) != nil && macC.signature(id: work.id) != nil)
                await syncA.syncNow()
                check("서명 동기화: 새 기기의 서명이 다른 기기에도 간다", macA.signature(id: mine.id) != nil)

                // 저장 파일을 다시 열어도 규칙 시각과 지운 기록이 남는다
                let reopened = SignatureStore(url: root.appending(path: "a.json"))
                check("서명 동기화: 지운 기록과 규칙 시각을 파일에 남긴다",
                      reopened.deleted.contains { $0.id == personal.id } && reopened.rulesUpdatedAt > .distantPast)

                // 끄면 이 기기의 서명은 그대로이고 더는 맞추지 않는다
                await syncC.setEnabled(false)
                macC.update(id: mine.id, html: "<p>끈 뒤에 고침</p>")
                try? await Task.sleep(for: .milliseconds(1800))
                await syncA.syncNow()
                check("서명 동기화: 끄면 더는 다른 기기로 보내지 않는다", macA.signature(id: mine.id)?.html != "<p>끈 뒤에 고침</p>")
                UserDefaults.standard.removeObject(forKey: SignatureCloudSync.enabledKey)
                try? FileManager.default.removeItem(at: root)
            }

            // 다른 기기가 옮기거나 지운 메일(404): 오류 창 없이 목록에서 빼고 알린다
            model.selectedFolderID = "inbox"
            try? await Task.sleep(for: .seconds(0.5))
            if let victim = model.messages.last {
                // 서버(데모)에서만 지운다: 앱의 목록에는 아직 있다 (미리 받은 기억도 지운다).
                // 앞서 돌던 미리 받기가 그 사이 이 메일을 다시 기억에 넣지 않게 먼저 멈춘다.
                model.prefetchTask?.cancel()
                try? await Task.sleep(for: .seconds(0.3))
                model.detailCache.remove(victim.id)
                try? await model.service.deleteMessage(id: victim.id)
                model.errorMessage = nil
                model.selectedMessageID = victim.id
                try? await Task.sleep(for: .seconds(0.6))
                check("없는 메일을 열면 오류 창 대신 목록에서 빼고 '찾을 수 없음'을 보인다",
                      model.errorMessage == nil && model.missingMessageNotice && !model.messages.contains { $0.id == victim.id },
                      "error=\(model.errorMessage ?? "nil") notice=\(model.missingMessageNotice) inList=\(model.messages.contains { $0.id == victim.id }) shown=\(model.displayedMessageID ?? "nil") detail=\(model.detail?.id ?? "nil")")
            }

            // Exchange 한도: 동시에 나가는 요청 수를 묶는다 (넘으면 기다렸다가 차례로)
            let gate = RequestGate(limit: 2)
            await gate.acquire()
            await gate.acquire()
            var third = false
            let waiting = Task { await gate.acquire(); third = true }
            try? await Task.sleep(for: .seconds(0.1))
            let blocked = !third
            gate.release()
            try? await Task.sleep(for: .seconds(0.1))
            check("요청 관문: 한도를 넘는 요청은 자리가 날 때까지 기다린다", blocked && third, "\(blocked) \(third)")
            waiting.cancel()
            gate.release(); gate.release()

            // M24 iCloud·Gmail: IMAP 응답을 앱의 메일로, id로 계정을 찾는다 (서버 연결 없이)
            let fetchLine = Data("* 1 FETCH (UID 5 FLAGS (\\Seen) ENVELOPE (NIL \"Hi\" ((\"A\" NIL \"a\" \"x.com\")) NIL NIL NIL NIL NIL NIL \"<m@x>\"))\r\n".utf8)  // l10n: data
            if case .untagged(let values) = IMAP.parse(fetchLine), let items = IMAP.fetchItems(values),
               let m = IMAP.summary(items, account: "icloud-test", path: "INBOX") {
                check("M24 IMAP 목록 응답을 메일로 바꾼다 (제목, 보낸 사람, 읽음)",
                      m.subject == "Hi" && m.from?.emailAddress.address == "a@x.com" && m.isRead == true, m.id)
                check("M24 IMAP 메일 id로 계정을 찾는다", model.router.accountID(forMessage: m.id) == "icloud-test",
                      model.router.accountID(forMessage: m.id) ?? "nil")
            } else {
                check("M24 IMAP 목록 응답을 메일로 바꾼다 (제목, 보낸 사람, 읽음)", false, "parse")
            }

            // 공유 사서함 동기화: 같은 로그인으로 다른 사서함을 계정처럼 더하고 뺀다 (데모: 서버 연결 없이)
            if let owner = model.accounts.sharedOwners.first {
                let before = model.accounts.accounts.count
                try? await model.addSharedMailbox(address: " Team@Demo.Example ", ownerID: owner.id)
                let shared = model.accounts.accounts.first { $0.shared != nil }
                check("공유 사서함: 더하면 계정 목록에 그 주소로 들어간다",
                      model.accounts.accounts.count == before + 1 && shared?.email == "team@demo.example", shared?.email ?? "nil")
                check("공유 사서함: 주인 계정의 로그인을 같이 쓰고, 보낸 사람 이름은 주인 이름이 아니다",
                      shared?.auth === owner.auth && shared?.senderName == nil)
                check("공유 사서함: 폴더를 불러와 사이드바 구역이 생긴다",
                      shared.map { !(model.accountFolders[$0.id] ?? []).isEmpty } == true)
                check("공유 사서함: 규칙·차단·자동 응답 계정에는 들어가지 않는다",
                      !model.exchangeAccounts.contains { $0.shared != nil })
                var duplicate = false
                do { try await model.addSharedMailbox(address: "team@demo.example", ownerID: owner.id) } catch { duplicate = true }
                check("공유 사서함: 같은 주소는 두 번 더하지 않는다", duplicate && model.accounts.accounts.count == before + 1)
                var invalid = false
                do { try await model.addSharedMailbox(address: "주소 아님", ownerID: owner.id) } catch { invalid = true }  // l10n: data
                check("공유 사서함: 잘못된 주소는 오류", invalid)
                if let shared { model.signOut(accountID: shared.id) }
                check("공유 사서함: 빼도 주인 계정은 로그인된 채로 남는다",
                      model.accounts.accounts.count == before && owner.auth.isSignedIn
                      && model.accounts.accounts.contains { $0.id == owner.id })
            }

            print(failures == 0 ? "SELFTEST PASS \(count) checks" : "SELFTEST FAIL \(failures) of \(count) checks")
            finish(code: failures == 0 ? 0 : 1)
        }
    }

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        count += 1
        lastCheck = name
        if !ok { failures += 1 }
        print(ok ? "PASS \(name)" : "FAIL \(name)\(detail.isEmpty ? "" : ": \(detail)")")
    }

    /// Quits through NSApp.terminate, never exit(), and closes sheets first:
    /// an open sheet refuses terminate, and the run would wait forever.
    static func finish(code: Int32) {
        exitCode = code
        for window in NSApp.windows { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
        NSApp.terminate(nil)
    }
}
