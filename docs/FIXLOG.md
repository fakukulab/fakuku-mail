# Fix log

## 2026-12-25 큰 첨부(20MB)를 Finder로 끌어 놓으면 앱이 멈춤

증상: 받은 메일의 큰 첨부 카드를 끌어 Finder에 놓는 순간 앱이 멈춘다 (계속 재현).
원인: 메일을 열 때 미리 받는 첨부는 하나 10MB까지라 20MB 첨부는 내용이 없다. 50fa6c1(12-07)이 그런 첨부를 놓을 때
메인 액터(`loadedAttachment`)에서 받도록 바꿨다. 놓는 쪽은 파일을 받을 때까지 메인 스레드를 멈추고 기다리므로, 메인 스레드에서
받으려는 일과 서로 기다리며 멈췄다. 2026-11-05에 고친 무지개 휠과 같은 원인이고, 그때 정한 규칙을 어겼다.
고침: 받지 않은 첨부는 미리 만든 Graph 요청(토큰 포함)으로 메인 스레드 밖에서 받는다(`AttachmentDrag.download`).
끌기를 시작할 때 받기 시작해 놓을 때의 기다림을 줄이고, 여러 번 요청돼도 한 번만 받는다. 요청을 만들 수 없으면(IMAP, 토큰이 곧 끝남)
받기만 시작하고 "받는 중, 잠시 뒤 다시 끌기" 안내를 띄운다. 공유 사서함도 같은 길(`/users/{주소}`)을 쓴다.
검사: 셀프 테스트가, 바로 받을 수 없는 큰 첨부를 끌면 빈 끌기와 안내를 돌려주는지 본다 (메인 스레드에서 받는 길이 다시 생기지 않게).
규칙(다시): 끌기·대지 공급자 안에서 메인 액터 일을 기다리지 않는다. `@MainActor` 클로저를 공급자에 넘기지 않는다.

## 2026-12-15 쓰기 창: 한참 쓰다 갑자기 본문에 글자가 안 쳐짐, 앱을 다시 켜야 됨

증상: 새 메일·답장·전달의 본문 칸에 쓰다가 어느 순간부터 입력이 안 된다. 앱을 다시 켜면 된다.
원인: 본문 편집기는 WKWebView이고 글자 처리는 따로 도는 WebContent 프로세스가 한다. 이 프로세스가 꺼지면(메모리 부족, WebKit 오류)
본문은 보이기만 하고 입력을 받지 않는다. `RichTextController`에 `webViewWebContentProcessDidTerminate`가 없어 다시 띄우지 않았다.
고침: 꺼지면 마지막 본문(`html`, 글자마다 받아 둔 값)으로 편집기 페이지를 다시 읽고, 쓰던 중이었으면 초점을 돌려준다. 로그에 "editor web process terminated"를 남긴다.
검사: 셀프 테스트가 편집기 웹 프로세스를 SIGKILL로 끈 뒤 본문이 남고 다시 입력되는지 본다 (고치기 전 FAIL 확인).

## 2026-12-06 쓰기 창: 저장 안 함으로 닫을 때 창이 늦게 닫힘, 큰 그림이 있으면 입력이 늦게 보임 (1.0.13)

증상 1: 메일을 쓰다가 닫고 "저장하지 않음"을 누르면 창이 한참 뒤에 닫힌다.
원인 1: 창을 닫기 전에 서버 일을 모두 기다렸다: 저장 중이면 끝나기를 기다리고(최대 15초, 2초 자동 저장 뒤로 더 자주 겹쳤다), 임시 보관함 초안을 지우고, 폴더·목록을 다시 불렀다.
고침 1: 바로 끝나는 부분(`beginDiscard`: 이 Mac 사본 지움, 더는 저장 안 함)만 하고 창을 닫은 뒤, 서버 정리(`finishDiscard`)는 뒤에서 한다. 삭제 단추도 같다.

증상 2: 큰 그림(붙여넣은 화면, 서명 그림)이 든 메일에서 글자를 치면 화면에 늦게 나타난다.
원인 2: 글자를 칠 때마다 편집기가 HTML 전체를 보내면 작성 창이 다시 그려지며 "본문 그림 수"(안내 문구용)를 세는데(한 번에 서너 번), 이 계산이 큰 본문에서 매우 느렸다 (4MB 본문에서 0.53초). 수 MB 문자열에서 Swift 문자열 위치 변환과 주소 복사·소문자 변환을 되풀이했다.
고침 2: 계산을 UTF-16 위치만 쓰도록 고쳐 약 12배 빠르게(0.53초 → 0.044초), 글자마다가 아니라 입력이 0.4초 멈추면 메인 스레드 밖에서 한 번만 센다. 편집 횟수(`bodyRevision`)는 화면이 읽지 않게 해 글자마다 작성 창을 다시 그리지 않는다.

증상 3 (같은 날 사용자 확인): 계속 치다 보면 중간에 글자가 조금씩 늦게 보이고, 잠깐 멈췄다 다시 치면 바로 보이다가, 또 중간에 늦어진다.
원인 3: 쓰는 동안의 자동 저장이 메인 스레드에서 무거운 일을 했다: 첨부 파일 읽기, 본문 그림 해석(base64 풀기), MIME 만들기(base64 다시 만들기), 이 Mac 사본 JSON 쓰기. 4MB 본문에서 `prepare`만 805ms (릴리스 빌드, 셀프 테스트로 잼). 계속 치는 중에도 8초(이 Mac)·20초(서버)마다 돌아 그때마다 입력이 밀렸다 (1.0.12에서는 5초마다였다). 서버 저장은 같은 일을 두 번 했다.
고침 3: 자동 저장의 무거운 일을 메인 스레드 밖으로 옮겼다 (`saveLocallyOffMain`, `prepareOffMain`). 보내기 입력을 만드는 것만 메인에서 하고(글 복사 정도), 준비와 파일 쓰기는 `Task.detached`. 메인 밖 저장이 나중에 끝나 더 새로운 사본을 덮거나 지운 사본을 되살리지 못하게 `LocalSaveSequencer`로 쓰는 순간에 최신인지 확인한다. 창을 닫거나 앱을 끝낼 때만 예전처럼 메인에서 바로 저장한다 (`saveLocally`).

원인 4 (글자마다 드는 비용, 같은 날 측정): 편집기는 글자마다 본문 HTML 전체를 앱으로 보낸다. 실제 웹 보기로 4MB 본문을 재 보니 앱 쪽 수신이 글자마다 139ms였다 (웹 쪽 `innerHTML` 만들기는 7~10ms, 앱으로 넘기기는 0.5ms). `RichTextController.html`이 관찰 대상이라, 바뀔 때마다 Observation이 새 값과 이전 값을 비교했는데 수 MB 문자열 비교가 139ms였다. 아무 화면도 이 값을 읽지 않는다.
고침 4: `html`을 관찰하지 않는다 (`@ObservationIgnored`): 수신 139ms → 0.01ms.
고침 5: "저장"으로 닫을 때도 창을 먼저 닫는다. 이 Mac에는 이미 저장돼 있고(자동 저장 + 닫을 때), 임시 보관함 저장은 창이 닫히며 뒤에서 이어진다 (`windowClosed`). 서버 저장이 실패해도 창은 닫히고 이 Mac 사본이 남아 다음에 올라간다.
남은 것: 웹 쪽이 글자마다 `innerHTML`(4MB에서 7~10ms)을 만든다. 웹 프로세스 안의 일이라 앱 입력은 막지 않는다.

## 2026-12-02 받는 사람 칸에서 주소를 입력하다 앱이 꺼짐 (1.0.11)

증상: 새 메일의 받는 사람 칸에 입력하다가 EXC_BREAKPOINT. 꺼진 곳은 `AddressSuggestionPanel.tableView(_:viewFor:row:)`의 `items[row]` (Index out of range).
원인: `hide()`가 `items`만 비우고 표는 그대로 둬서, 다음 레이아웃 때 표가 예전 줄 수로 줄을 물었다.
고침: `hide()`에서 `table.reloadData()`, `viewFor`는 범위 밖 줄이면 nil.

## 2026-11-30 큰 서명·본문 그림이 있으면 "메시지를 저장하지 못했습니다" (1.0.11)

증상: 초안을 저장하면 "본문 안 그림(서명, 인용문 포함)이 너무 커서 보낼 수 없습니다" 알림이 뜨고 임시 보관함에 저장되지 않는다.
원인: Graph 요청은 4MB 한도라 큰 첨부는 업로드 세션으로 따로 올리는데, 본문 안 인라인(cid) 그림은 MIME에 남아 있어 그림만으로 한도를 넘으면 `mimeTooLarge`로 막혔다. 초안은 첨부 보정을 쓰지 않으므로 안내의 "첨부 보정을 켜라"도 맞지 않았다.
고침: `MIMEBuilder.buildForGraph`가 한도를 넘으면 큰 첨부와 인라인 그림 중 큰 것부터 업로드로 옮기고(본문의 `cid:`는 그대로), 올릴 때 `isInline`과 `contentId`를 붙인다. `OutgoingAttachment.contentID`, 이 Mac 임시 저장(`PendingDraft.Upload.contentID`)도 같이 옮긴다.
남은 것: 그림을 다 빼도 본문 글만 4MB를 넘으면 같은 알림이 뜬다.

## 2026-11-15 읽은 메일이 한참 뒤에야 읽음으로 보이고, 읽지 않은 수가 늦게 줄었다

원인 1: 읽음 처리를 본문을 서버에서 받은 다음에 했다. 큰 메일이나 요청이 몰리면 몇 초 걸렸다.
원인 2: 화면은 먼저 바꿨지만, 서버가 바꾸기 전에 떠난 새로 고침(목록, 폴더 수, 대화, 본문)이 옛 상태로 화면을 덮었고 다음 새로 고침(2분)까지 그대로였다.
고침: 목록 줄로 바로 읽음 처리. `readMarks`로 서버가 반영하기 전의 응답에 이 Mac의 상태를 덮고, 폴더 수는 서버 수 + 보내는 중인 변경. 자리 잡은 뒤 폴더 수를 한 번 더 받는다.
주의: 폴더 수를 "화면 수 그대로 두기"로 하면 그 사이 온 새 메일이 수에 안 잡힌다 (S-024 배지 검사가 잡았다).

## 2026-11-13 잠자기에서 깬 직후 앱이 꺼짐 (1.0.5, iCloud·Gmail)

증상: 깨고 57초 뒤 EXC_BREAKPOINT. 꺼진 곳은 NSURLSession-delegate 큐의 `CheckedContinuation.resume(throwing:)`, 완료 처리 모양은 `(NSData?, Bool, NSError?)` = `URLSessionStreamTask.readData`.
원인: 끊긴 연결에서 읽기 완료 처리가 두 번 왔고, Swift가 자동으로 만든 async `readData`/`write`는 두 번째에 앱을 멈춘다.
고침: `Mail/StreamTask+Once.swift`의 `readOnce`/`writeOnce`가 완료 처리를 직접 받아 처음 한 번만 넘긴다. IMAP·SMTP는 이것만 쓴다.

## 2026-11-12 메시지 회수 기능을 넣었다가 뺐다: Graph beta `POST /me/mailFolders/sentitems/messages/{id}/recall`은 서버가 받지 않는다 ("Resource not found for the segment 'recall'", 2025-11 Microsoft Q&A에도 같은 보고). 다시 넣으려면 먼저 실제 계정으로 이 주소가 202를 주는지 확인하고, Content-Type과 본문 `{}`를 보낼 것.

## 2026-11-08 "작업을 완료할 수 없습니다. 소켓이 연결되지 않았음" 알림 (iCloud·Gmail, 1.0.4)

증상: 1.0.4에서 오류 알림. NSPOSIXErrorDomain 57(ENOTCONN)의 시스템 문구다.
원인(유력): 끊긴 IMAP 연결(잠자기·네트워크 바뀜)이 URLError가 아니라 POSIX 오류로 왔다. `IMAPConnection.run`은 URLError의
networkConnectionLost·timedOut만 다시 붙었고, `OfflineError.isOffline`도 URLError만 봐서 그대로 알림이 됐다.
사용자 확인: 맥을 잠자기에서 깨운 뒤에 떴다 (1.0.4의 로그인 순서 고침과는 상관없다).
고침: `OfflineError.isSocketLost` (EPIPE, ENETDOWN, ENETUNREACH, ECONNABORTED, ECONNRESET, ENOTCONN, ETIMEDOUT, EHOSTUNREACH,
감싼 오류 포함). 이 오류면 한 번 다시 붙고, 그래도 안 되면 오프라인으로 처리해 알림 대신 저장된 메일을 보인다.

## 2026-11-08 앱을 켜면 "메일 서버 오류: Please login first" (iCloud·Gmail)

증상: 1.0.3으로 자동 업데이트한 뒤 다시 켜자 오류 알림이 먼저 떴다 (그 뒤로는 정상).
원인: 켜질 때 연결을 미리 여는 `warmUp()`이 `connectIfNeeded()`를 차례 지키기(acquire) 없이 불렀다. `connectIfNeeded()`는
연결(task)을 먼저 두고 인사·LOGIN을 기다리는데(actor는 await 사이에 다른 호출을 받는다), 그 사이 폴더 불러오기가 `task != nil`만 보고
로그인 전에 SELECT를 보냈다 → 서버가 "Please login first". 업데이트와는 상관없이 켜질 때 타이밍이 겹치면 생긴다.
고침: 로그인까지 끝나야 `ready`. 연결·로그인 중이면 그 일(`connecting`)을 다 같이 기다린다 (IMAPConnection).

## 2026-11-08 NSTableView 재진입 경고가 아직 남은 곳 (조사, 고치지 않음)

증상: 셀프 테스트 중 "WARNING: Application performed a reentrant operation in its NSTableView delegate"가 3~4번
(S-042 정렬을 바꾼 뒤, S-024 알림을 눌러 메일을 열 때 2번, S-046 스마트 메일상자 폴더 조건). 사이드바를 누르거나 화살표로 옮길 때는 나지 않았다.
조사: lldb로 NSLog에 멈춰 본 호출 순서에 앱 코드가 없다. SwiftUI `OutlineListCoordinator.diffRows` → `-[NSTableView endUpdates]` →
`_doAutomaticRowHeightsForInsertedAndVisibleRows` → 줄 높이 캐시가 표 크기를 다시 재며 자기 자신을 또 부른다. 경고를 낸 표는
접근성 이름이 없는 표(메일 목록)였다. 사이드바("사이드바")가 아니다.
시도: 미리보기 자리를 늘 두어(`lineLimit(_, reservesSpace: true)`) 줄 높이를 같게 해 봤지만 3번으로 줄었을 뿐이라 되돌렸다.
결론: SwiftUI List(자동 줄 높이) 안쪽의 일이고 동작에는 영향이 없다. 없애려면 메일 목록을 NSTableView로 직접 만들어야 한다 (큰 일).
macOS가 이 경고를 assert로 바꾸면 그때 다시 본다.

## 2026-11-08 셀프 테스트가 "검사 0개"로 4분 뒤 TIMEOUT (메인 창이 뜨지 않음)

증상: `tools/selftest.sh`가 "SELFTEST start" 뒤 아무 검사도 하지 않고 4분 뒤 끝났다. 어제 통과한 1.0.2 배포판도 똑같았고, 가끔은 다시 돌리면 통과했다.
원인: 터미널에서 실행 파일을 바로 켜면 macOS가 앱을 앞으로 가져오지 않을 때가 있고(`NSApp.activate()`는 요청일 뿐), 그러면 SwiftUI가 메인 창(`Window "main"`)을 만들지 않는다. 앱은 멈춘 것이 아니라 창 없이 기다리고 있었다 (창 목록에 창 0개).
고침: selftest.sh가 5초 안에 "메인 창이 떴습니다"가 없으면, 셀프 테스트 앱이 아직 켜져 있을 때만 `open`으로 한 번 깨운다 (Dock 아이콘을 누른 것과 같다). 앱이 꺼진 뒤에 `open`하면 실제 계정 앱이 켜지므로 켜져 있는지 먼저 본다.

## 2026-11-01 Build failed: non-Sendable 'any MailService' cannot exit main actor (SelfTest.swift)

Symptom: `swift build` stopped at SelfTest.swift: "non-Sendable type 'any MailService' of property 'service' cannot exit main actor-isolated context".
Cause: a local `async` function declared inside a `Task { }` closure does not inherit the main actor. It read `model.service`, which belongs to the main actor.
Fix: mark local async helpers `@MainActor` (`draftCount`, `open` in SelfTest.swift).
Rule: Always write `@MainActor` on local `async` functions that touch the model or views.

## 2026-11-01 Warning: '@preconcurrency' on ASWebAuthenticationPresentationContextProviding has no effect

Symptom: build warning in GraphAuth.swift.
Cause: the macOS 26 SDK already marks the protocol `@MainActor`.
Fix: plain conformance; the main-actor method is the witness.
Rule: Before adding `@preconcurrency` or `nonisolated` to an AppKit or WebKit delegate, check whether the SDK already marks it `@MainActor`.

## 2026-11-01 Archive could not be undone with Command-Z

Symptom: after Archive (menu, toolbar, or context menu), Command-Z did nothing.
Cause: `archiveSelected()` passed `undoManager: nil` to `moveSelected`; only Delete registered an undo.
Fix: every Archive caller passes the window's undo manager; the self-test now undoes both Archive and Delete.
Rule: Every destructive or moving action takes the window's UndoManager, and the self-test calls `undo()` on it.

## 2026-11-01 View > Organize by Conversation shortcut did nothing

Symptom: Option-Command-T did not toggle conversations.
Cause: Option-Command-T is macOS's Show/Hide Toolbar (from `ToolbarCommands`), which wins. The toggle also kept
`@AppStorage` inside `Commands`, which does not redraw the menu.
Fix: Control-Command-T; the App owns `@AppStorage("list.threaded")` and passes a binding to `MailCommands`.
Rule: Before picking a menu shortcut, check the standard View, Edit, and Window menu shortcuts; keep menu state in the App.

## 2026-11-01 Build failed: missing return in DemoMailService.conversation

Symptom: "missing return in instance method expected to return '[MailMessage]'" and "result of call to 'flatMap' is unused".
Cause: adding `try checkOnline()` as a first line turned a single-expression body into two statements, so the implicit return was gone.
Fix: `return store.flatMap { ... }`; checked every value-returning demo method has an explicit return.
Rule: When adding a line to a single-expression function body, add `return` to the expression.

## 2026-11-01 Printed mail had no header

Symptom: File > Print / Command-P printed the message body without the subject, from, to, and date header.
Cause: the menu item was enabled only with `hasMessage` (a list row selected and its detail loaded). When it was
disabled, Command-P went down the responder chain to the body WKWebView, whose NSView `print(_:)` prints only the body.
The header was also placed before a full HTML document's `<html>` instead of inside its `<body>`.
Fix: `MailWebView` overrides `printView(_:)` (AppKit's `print:` as Swift names it) and calls the app's header print; the menu is enabled whenever a message
is shown (`canPrint`); the header goes right inside `<body>`, and plain-text mail becomes HTML first.
Rule: When a web view shows content the app prints, override `printView(_:)` so every path prints the same thing. AppKit's `print:` is `printView(_:)` in Swift.

## 2026-11-02 Meeting answer showed "수락함" but the calendar did not change (investigating)

Symptom: on a same-org Teams invite, Accept showed "수락함", but the meeting did not appear in the Outlook calendar,
and Tentative afterwards did not change the label.
Cause (so far): the app set the label from the request's 2xx alone. Exchange answers meeting responses asynchronously,
so a 2xx does not prove the calendar changed, and the label hid the real server state.
Fix: after responding, the app reads the event back (1, 2, 3 s) and shows the server's responseStatus; if it does not
match, or the event cannot be found, it says so with the server state. Root cause on the server side still open.
Rule: Never show a server-side state the app only assumed; read it back and show what the server says.

## 2026-11-02 Build failed: main actor-isolated conformance of 'Category' to 'Decodable'

Symptom: "main actor-isolated conformance of 'Category' to 'Decodable' cannot satisfy conformance requirement for a 'Sendable' type parameter 'T'" in MailService.swift, plus a key path error after it.
Cause: the app target's default isolation is the main actor, so a struct declared there (even inside a function) has a main-actor Decodable conformance; `GraphList<T: Decodable & Sendable>` needs a nonisolated one.
Fix: `OutlookCategory` lives in ExchangeMailKit (no default isolation).
Rule: Types used as `GraphList<T>` or sent across actors go in ExchangeMailKit, not in the app target.

## 2026-11-02 도구 막대 사용자화를 누르면 앱이 꺼짐 (S-044)
- 증상: 메인 창에서 보기 > 도구 막대 사용자화…를 누르면 앱이 종료된다. 메시지 창은 괜찮다.
- 원인: 사용자화 시트는 도구 막대 항목을 창의 SwiftUI 환경 밖에서 다시 그린다. 필터·정렬 메뉴가
  `@Environment(AppModel.self)`로 모델을 읽어, 환경에 모델이 없어 멈췄다.
- 고침: `FilterMenu(model:)`, `SortMenu(model:)`로 모델을 직접 넘긴다. 도구 막대 항목 안의 뷰는 환경 객체를 읽지 않는다.
- 이전 단계: 열마다 따로 단 `.toolbar`는 창 전체의 사용자화를 껐다 → NavigationSplitView에 `.toolbar(id:)` 하나.
- 다시 꺼짐 (충돌 보고서): `NSToolbarConfigPanel`이 항목을 스냅숏할 때 `NSSearchToolbarItemView _updateWidthConstraints`가
  제약 예외를 던졌다. 앞의 원인 추정(환경 객체)은 틀렸다. 고침: `.searchable(placement: .sidebar)`로 검색 칸을 도구 막대에서 뺐다.
  규칙: 사용자화 도구 막대가 있는 창에는 `.searchable(placement: .toolbar)`를 쓰지 않는다.

## 2026-11-02 검색 범위가 두 번 보임, ⌥⌘F가 검색 칸에 들어가지 않음
- 증상: 사이드바의 `.searchable`이 "이 폴더 / 모든 폴더"를 두 번 그리고 구분선이 잘렸다. 직접 만든 도구 막대 검색 칸은 ⌥⌘F로 초점을 받지 못했다.
- 원인: 사이드바 배치의 시스템 검색 칸이 범위를 열마다 그린다. 도구 막대 항목은 창 본문과 다른 곳에 그려져 `@FocusState`가 닿지 않는다.
- 고침: `MailSearchField`(평범한 TextField + 범위 메뉴)를 본문 도구 막대 오른쪽 끝에 두고, ⌥⌘F는 `SearchFieldFocus`가 AppKit에서 placeholder "검색" 칸을 찾아 첫 응답자로 만든다.
- 규칙: 도구 막대 안의 컨트롤에 초점을 줄 때는 SwiftUI `@FocusState`에 기대지 않는다.

## 2026-11-02 엑셀에서 저장한 CSV를 가져오지 못함 (S-051)
- 증상: CADEX 방문객 CSV(UTF-8 BOM, CRLF)를 그룹에 가져오면 아무도 들어오지 않았다.
- 원인: Swift는 "\r\n"을 글자 하나(grapheme)로 본다. CSV 파서가 "\n"이나 "\r"만 줄바꿈으로 봐서 파일 전체가 한 줄이 되었다.
- 고침: 파싱 전에 "\r\n"과 "\r"을 "\n"으로 바꾼다. 테스트 `mergeCSVWindowsLineEndings`.
- 규칙: Swift에서 글자 단위로 줄을 나눌 때는 먼저 줄바꿈을 "\n"으로 맞춘다.

## 2026-11-02 "이 첨부는 파일이 아니라서 저장할 수 없습니다"
- 증상: 받은 메일의 첨부를 저장·열기하면 위 오류가 났다.
- 원인: Graph `GET /messages/{id}/attachments` 목록은 큰 파일과 첨부된 메일(itemAttachment)의 내용(contentBytes)을 빼고 준다.
  앱은 목록의 내용만 썼다. 같은 이유로 큰 첨부는 전달할 때 말없이 빠졌다.
- 고침: `AppModel.loadedAttachment`가 내용이 없으면 `GET /attachments/{aid}/$value`로 받아 채운다 (첨부된 메일은 .eml).
  미리 보기, 열기, 다운로드, 모두 다운로드, 전달이 모두 이 길을 쓴다. OneDrive 링크 첨부는 Outlook 웹으로 안내한다.
- 규칙: 첨부 내용은 목록에 있다고 가정하지 않는다.

## 2026-11-02 깃발 색 메뉴가 글자만, 그다음 강조색 한 가지로 보임
- 증상: 깃발 색 메뉴에 아이콘이 안 보이다가, 보이게 한 뒤에는 일곱 깃발이 모두 강조색이었다.
- 원인: macOS 메뉴는 Label의 아이콘을 기본으로 숨기고(`.labelStyle(.titleAndIcon)` 필요), SF Symbol 그림은 모양만 써서 강조색으로 덧칠한다.
- 고침: 색 깃발을 비트맵(NSBitmapImageRep)으로 한 번 그려 `Image(nsImage:)`로 넘긴다 (`FlagColor.flagImage`).
- 규칙: 메뉴에서 색이 남아야 하는 아이콘은 기호가 아닌 비트맵으로 넘긴다.

## 2026-11-03 Siri 명령(App Intents) 메타데이터를 swift build로 만들기
- 증상: 빌드는 되지만 Siri·단축어에 명령이 안 보임. Metadata.appintents가 앱에 없었다.
- 원인 1: `-emit-const-values`만 주면 전체 모듈 최적화 빌드에서 .swiftconstvalues가 생기지 않는다 → `-emit-const-values-path`로 자리를 정한다.
- 원인 2: `appintentsmetadataprocessor`는 링커의 dependency_info로 AppIntents.framework 링크 여부를 본다 → `-Xlinker -dependency_info`.
- 원인 3: 빌드 결과 폴더는 심볼릭 링크라 `find -L`로 찾는다.
- 고침: build.sh가 위 옵션으로 빌드하고 tools/make_intents.sh가 메타데이터를 만든다 (Xcode 27B52에서 확인).
- 규칙: 매개변수(@Parameter)가 있는 인텐트는 nonisolated struct로 둘 수 없다 → `@preconcurrency AppIntent`.

## 2026-11-03 나의 Mac에 상자를 고르면 앱이 꺼짐 (도구 막대)
- 증상: 메일상자를 가져와 고르자마자 종료. 충돌 위치 `-[NSToolbarItemViewer _configurePositioningConstraints]` → `-[__NSArrayM insertObject:atIndex:]`.
- 원인: 가운데·오른쪽 열의 뷰를 `if`로 통째로 바꿨다. 그 열에 달린 사용자화 도구 막대(`.toolbar(id: "mail")`) 항목이 빠졌다 들어가며 AppKit이 도구 막대를 다시 짜다 예외.
- 고침: 열 뷰(MessageListView, MessageDetailView)는 그대로 두고 나의 Mac에 화면을 `.overlay`로 덮는다. 제목은 model.listTitle.
- 규칙: `.toolbar(id:)`가 달린 열이나 창의 뷰는 조건에 따라 바꾸지 않는다. 안의 내용만 바꾸거나 덮는다.

## 2026-11-03 나의 Mac에 상자를 열 때마다 다시 읽음
- 증상: 상자를 고를 때마다 "메일을 읽는 중…"이 반복되고 느리다 (상자가 여러 개일 때 특히).
- 원인: 열 때마다 mbox 전체를 첨부까지 해석했고, 메모리에 기억하는 상자는 최근 4개뿐이었다. 목록 미리보기도 그릴 때마다 HTML에서 뽑았다.
- 고침: 가져올 때 목록 색인(<id>.index-v1.json: 요약, 미리보기, 검색 글, 파일 안 위치)을 만들어 두고 열 때는 색인만 읽는다.
  본문·첨부는 고른 메일 한 통만 그 위치에서 읽는다 (ArchiveIndex). 예전에 가져온 상자는 처음 열 때 한 번 색인을 만든다.

## 2026-11-03 메일 여는 속도
- 본문 JSON(큰 HTML)과 50통 목록 해석이 메인 스레드에서 돌아 큰 메일을 열 때 화면이 잠깐 멈췄다 → `decodedOffMain` (GraphMailService).
- 같은 메일을 다시 열어도 매번 서버를 기다렸다 → 연 메일 60통을 메모리에 기억 (`DetailCache`, AppModel+Prefetch). 읽음·깃발은 목록 줄 값으로 덮는다.
- ↓↑로 넘길 때마다 기다렸다 → 메일을 열면 다음 두 통과 이전 한 통을 미리 받는다.
- 본문을 받은 뒤에야 첨부 목록을 요청했다 → 목록 줄에 첨부 표시가 있으면 동시에 요청.
- 같은 대화 안을 오갈 때마다 대화를 다시 물었다 → 1분 동안 기억. 옮기기·지우기·깃발·중요도·복사 뒤에는 비운다.

## 2026-11-03 목록 스크롤이 끊김
- 목록이 다시 그려질 때마다 수백 통을 대화로 다시 묶었다(제목마다 정규식) → 메일·관련 메일·정렬이 그대로면 지난 결과를 쓴다 (`conversationMemo`). 정규식은 제목에 "["가 있을 때만.
- 줄마다 @AppStorage 두 개(미리보기 줄 수, 볼드체)를 따로 지켜봤다 → 목록이 한 번 읽어 넘긴다.
- 맨 끝 줄이 보여야 다음 쪽을 불러 끝에서 멈칫했다 → 끝에서 열 줄 전에 미리 부른다.

## 2026-11-03 메일을 누를 때마다 본문과 대화 목록이 깜빡임
- 원인 1: 본문 열이 `detail.id == displayedMessageID`일 때만 본문을 그려, 새 메일을 받는 동안(기억해 둔 메일도 Task 한 번) 진행 표시로 바뀌었다.
- 원인 2: 메일을 고를 때마다 `thread = []`로 대화 목록을 지웠다가 다시 채웠다 (같은 대화 안에서 옮겨도).
- 고침: 새 본문이 올 때까지 지금 메일을 그대로 둔다. 기억해 둔 메일은 didSet 안에서 바로 바꾼다 (`showCachedDetail`).
  같은 대화면 대화 목록을 지우지 않는다.

## 2026-11-03 본문 창 크기를 바꿀 때 느림
- 본문 열은 창·열 크기를 바꾸는 동안 수십 번 다시 그려진다. 그때마다 본문 HTML 전체를 훑는 일이 되풀이됐다:
  원격 그림 검사(정규식 여러 개), 캐시 키의 `content.count`(글자 수 세기는 전체를 훑는다), `page.html + css`(큰 문자열 새로 만들기 →
  웹 보기도 전체를 비교), 가져온 메일은 본문 그림을 data: 주소로 다시 만들기.
- 고침: 원격 그림 검사는 메일마다 한 번(`remoteContentMemo`), 키는 `utf8.count`, 서식까지 붙인 문서를 캐시해 같은 문자열을 넘긴다
  (`protectedPage(css:)`), 가져온 메일 문서도 캐시 (`ArchivedPageCache`).
- 규칙: 뷰 body에서 본문 크기에 비례하는 일을 하지 않는다. 필요하면 메일 id(와 크기)로 기억한다.

## 2026-11-03 대화 묶음의 수가 실제 대화와 다름
- 목록 줄의 수: 이 폴더에서 불러온 메일 + 보낸 편지함 최근 메일 중 같은 대화 + 제목으로 합친 대화. "관련된 메시지 포함"을 꺼도 다른 폴더를 셌다.
- 본문 위 대화 목록: 서버의 대화 전체(지운 편지함·임시 보관함·정크 포함), 제목으로 합친 다른 대화는 빠짐.
- 고침: 같은 규칙으로 센다. 대화 목록은 목록 줄이 합친 대화를 모두 가져오고, 임시 보관함·지운 편지함·정크·보낼 편지함은 양쪽 모두 빼며
  (그 폴더를 보고 있을 때는 넣는다), 설정을 끄면 양쪽 모두 이 폴더만. 대화를 열면 목록 줄의 수를 확인한 수로 바꾼다 (`threadCounts`).

## 2026-11-04 "요청이 너무 많습니다" (429)
- 원인: Exchange Online은 사서함 하나에 동시에 4개 요청까지 받는다. 메일 하나를 열 때 본문·첨부·대화·미리 받기 3통(동시에)·본문 그림마다 하나씩을
  한꺼번에 띄워 한도를 넘었다. 429가 오면 바로 오류 창을 띄웠다.
- 고침: 모든 Graph 요청이 `RequestGate`(동시 4개)를 지난다. 429·503이면 Retry-After만큼(없으면 2·4·8초) 쉬고 세 번까지 조용히 다시 보낸다.
  막힌 뒤 2분 동안 미리 받기를 쉬고(`GraphThrottle`), 미리 받기는 한 통씩 차례로, 관문이 바쁘면 기다린다.
- 규칙: 새 기능이 Graph 요청을 늘리면 동시에 몇 개가 나가는지 본다. 급하지 않은 요청은 `GraphThrottle.isCalm`과 `gate.isBusy`를 본다.

## 2026-11-04 Siri 명령이 모두 아무 말 없이 사라짐
- 원인(가장 유력): 한국어·영어 지원(S-054)에서 개발 언어를 en으로 바꿨다. 코드의 Siri 문구는 개발 언어(영어) 문구로 읽히고,
  한국어 Siri는 ko.lproj/AppShortcuts.strings에서 문구를 찾는데 그 파일이 없었다 → 한국어 Siri에 등록된 명령이 없었다.
- 고침: ko.lproj/AppShortcuts.strings (문구 그대로). tools/l10n.py가 코드의 Siri 문구가 en·ko 표에 모두 있는지 본다.
- 확인이 안 되면: 단축어 앱에서 FAKUKU Mail 동작을 직접 실행해 오류 글을 본다.

## 2026-11-04 메일을 열 때 "메일 서버 오류 (404): The specified object was not found in the store."
- 원인: 목록에 있는 메일이 서버에는 없다. 휴대폰 Outlook·다른 Mac·서버 규칙이 옮기면(옮기면 id가 바뀐다) 또는 지우면,
  앱은 새로 고치기 전의 목록에서 옛 id로 열었다. 오류 창을 그대로 띄웠다.
- 고침: 본문을 받다 404면 그 메일을 목록·기억(DetailCache, 대화)에서 빼고, 본문 열에 "메일을 찾을 수 없습니다"를 보이고, 목록을 조용히
  새로 고친다 (`forgetMissing`). 다른 동작의 404도 오류 창 대신 새로 고침 (10초에 한 번). 데모 서비스도 없는 메일에 Graph처럼 404.

## 2026-11-05 소개 페이지의 받은 편지함 스크린샷에 작성 창이 찍힘
- 원인: Snapshot이 "메인 창이 될 수 있는 첫 창"을 받은 편지함 창으로 여겼다. 복원된 작성 창이 먼저 있으면 그 창을 찍었다.
- 고침: 메인 창은 identifier "main"으로 찾고, 찍기 전에 다른 창을 닫는다.

## 2026-11-05 새 메일에서 주소를 두 번째 넣을 때 앱이 꺼짐 (NSWindow _postWindowNeedsUpdateConstraints)
- 원인: 받는 사람 칸을 SwiftUI 사용자 배치(TokenFlow: 마지막 입력 칸이 남은 폭을 다 쓰고, 기준선을 직접 계산)와
  AppKit 버튼(Menu) 토큰으로 만들었다. 토큰이 둘이 되자 크기 계산이 AppKit 제약 갱신과 서로를 다시 부르며 끝나지 않아
  AppKit이 예외로 앱을 멈췄다.
- 고침: 받는 사람 칸은 시스템 토큰 칸 NSTokenField (`Compose/RecipientField.swift`). 토큰 모양·⌄ 메뉴·자동완성·줄 바꿈을
  시스템이 한다. 높이는 `sizeThatFits`에서 셀 크기로만 알려 준다.
- 규칙: 입력 칸과 AppKit 기반 컨트롤을 섞는 사용자 Layout은 만들지 않는다. 토큰 입력은 NSTokenField.

## 2026-11-05 사이드바 구역 이름의 ⌄·새 폴더 단추가 펼치고 접을 때 좌우로 움직임
- 원인: 시스템 설정 "스크롤 막대 보기: 항상"이면, 구역을 펼쳐 목록이 길어질 때만 스크롤 막대가 생기고 그 폭만큼 줄이 좁아진다.
  줄 오른쪽 끝에 붙은 단추가 그만큼 왼쪽으로 밀렸다. `.scrollIndicators(.visible)`은 사이드바 List에 듣지 않았다.
- 고침: 사이드바의 NSScrollView 막대를 오버레이로 (`overlayScrollers()`, UI/WindowBehavior.swift). 막대가 내용 위에 겹쳐 폭이 바뀌지 않는다.
- 다시 (같은 날): 오버레이로 바꿔도 SwiftUI List가 줄 수가 바뀔 때 막대 모양을 되돌렸다 (녹화에서 굵은 막대가 그대로).
  사이드바는 `.scrollIndicators(.never)`로 막대를 그리지 않는다. 오버레이 고리는 목록 크기가 바뀔 때마다 다시 건다.

## 2026-11-05 첨부를 열면 "메일 서버 오류 (404): The specified object was not found in the store."
- 원인(가장 유력): Graph 주소에 메일·첨부 id를 그대로 넣었다. 첨부 id에는 `/`, `+`가 들어 있을 때가 있어 `/`가 경로를 나눴고,
  서버는 없는 개체로 보고 404를 돌려줬다.
- 고침: 경로에 넣는 모든 id를 `GraphPath.segment`로 퍼센트 인코딩 (MailService.swift). 첨부를 정말 못 찾으면
  오류 원문 대신 "찾을 수 없습니다… 목록을 새로 고칩니다". GraphError 404의 문구도 한국어 안내로.

## 2026-11-05 첨부를 끌어 작성 창에 가져가면 무지개 휠
- 원인: 끌기 공급자가 놓는 순간에 첨부를 서버에서 받도록(메인 액터 Task) 했다. 놓는 쪽(AppKit 대지)은 메인 스레드를 멈추고
  파일을 기다리므로, 메인 스레드에서 받으려는 일과 서로 기다리며 멈췄다.
- 고침: 끌기는 이미 받아 둔 내용만 넘긴다(NSItemProvider(contentsOf:)). 메일을 열 때 10MB 이하 첨부(모두 30MB)를 조용히
  미리 받고, 카드에 마우스를 올리면 그 첨부를 받는다. 아직이면 멈추지 않고 "받는 중, 잠시 뒤 다시 끌기"를 알린다.
- 규칙: 끌기·대지 공급자 안에서 메인 액터 일(네트워크 포함)을 기다리지 않는다.

## 2026-11-05 build.sh: "unable to open dependencies file … ExchangeMail_dependency_info.dat", "Ld … failed"
- 원인: Xcode 27(27B52)의 swift build는 새 빌드 시스템으로 링커 기록(dependency_info)을 스스로 남긴다. build.sh가 Siri 메타데이터용으로
  `-Xlinker -dependency_info`로 위치를 바꾸자 빌드 시스템이 자기 기록을 찾지 못해 링크 단계가 실패했다. 그런데도 예전 실행 파일이
  남아 있어 "installed"까지 진행됐다.
- 고침: 이 오류가 나면 위치 지정만 빼고 다시 빌드하고, make_intents.sh는 빌드 시스템이 남긴 기록을 찾아 쓴다. 빌드 로그에
  "Build failed"가 있으면 설치하지 않고 멈춘다.
- 다시 (같은 날): 보라색 테두리는 뜨지만 첨부가 들어가지 않았다. 작성 창의 `.dropDestination(for: URL.self)`가 앱 안에서 끈
  첨부 카드의 파일 주소를 꺼내지 못했다(Finder 파일은 받음). `.onDrop(of: [.fileURL])` + `loadObject(ofClass: URL.self)`로
  직접 꺼낸다 (`ComposeView.receiveFiles`). 끄는 쪽은 파일 주소(NSURL)와 파일 내용을 둘 다 바로 내준다 (`fileDragProvider`).
  셀프 테스트가 같은 receiveFiles 길로 첨부까지 확인한다.

## 2026-11-05 셀프 테스트 M17·S-055·없는 메일 실패 + "reentrant operation in its NSTableView delegate"
- 원인(가장 유력): 사이드바 구역 머리글의 `overlayScrollers()`가 사이드바 표가 줄을 그리는 도중(updateNSView)에 NSScrollView의
  막대 모양을 바꿨다 → AppKit 재진입 경고, 사이드바 선택이 흔들려 폴더·메일 선택이 풀렸다.
- 고침: 사이드바는 이미 `.scrollIndicators(.never)`이므로 그 고리를 뗐다.
- 첨부 끌기: 내용이 없으면 놓을 때 메인 스레드 밖에서 Graph에 바로 받는다(`AttachmentDrag.lazyProvider`, 미리 만든 요청과 토큰).
  끌기·놓기마다 "FAKUKU drag/drop:" 로그를 남긴다.
- 결론 (같은 날): 끄는 쪽(onDrag)은 불리고 파일도 넘기지만, 같은 앱 안의 SwiftUI 끌기는 작성 창에 내용 없이(타입 0개) 도착했다.
  작성 창이 내용 없는 끌기를 받으면, 1분 안에 마우스를 올린 받은 메일의 첨부를 받아 넣는다 (`droppedAttachmentFile`).
  Finder로 끄는 것과 Finder에서 끌어오는 것은 그대로 파일 주소로 오간다.
- 함께 고침: 첨부 임시 파일 폴더를 id 앞 64글자로 나눴는데 Exchange 첨부 id는 앞부분이 메일함 전체에서 같다 → 다른 메일의
  같은 이름 첨부가 같은 파일을 덮어썼다. id 전체의 해시로 나눈다 (`AttachmentDrag.folderName`).

## 2026-11-05 "WARNING: Application performed a reentrant operation in its NSTableView delegate"
- 원인: 사이드바 표가 선택을 바꾸는 도중(SwiftUI 바인딩 → selectedFolderID didSet)에 표·메뉴가 읽는 상태(지금 계정, 폴더,
  MenuState)를 바로 바꿨다. 스마트 메일상자 지우기는 골라진 줄을 먼저 없애 표가 선택을 바꾸는 중에 또 선택을 바꿨다.
- 고침: didSet은 검색어만 바로 지우고 나머지(계정 바꾸기, 메뉴, 목록 불러오기)는 다음 차례(Task)에. 골라진 스마트 메일상자는
  받은 편지함을 먼저 고르고 다음 차례에 지운다. (macOS가 이 경고를 앞으로 assert로 바꾼다고 예고했다)

## 2026-11-05 메일을 모두 읽었는데 사이드바·Dock의 읽지 않은 수 "1"이 한동안 남음
- 원인: 읽음으로 바꿀 때 지금 계정 폴더(`folders`)의, 그것도 고른 사이드바 항목의 수만 줄였다. M23 뒤로 사이드바 숫자와
  Dock 배지는 계정별 폴더(`accountFolders`)를 보므로 다음 새로 고침(기본 2분)까지 그대로였다. 모든 받은 편지함·깃발 표시·
  스마트 메일상자에서 읽으면 아무 수도 줄지 않았다.
- 고침: 메일이 실제로 있는 폴더(parentFolderId)의 수를 `folders`와 `accountFolders` 모두에서 바로 고친다 (`adjustUnread`).
- 다시 (같은 날): 사이드바만 고쳐서는 경고가 그대로였다. 표가 선택을 바꾸는 도중 앱이 `MenuState`(ObservableObject)를 바로
  발행해 메뉴·창이 그 자리에서 다시 계산됐다. `MenuState.update`가 다음 차례에 한 번만 발행한다.
- 다시 (같은 날, 셀프 테스트의 경고 위치로 찾음): 표의 줄을 바꾸는 것과 그 표의 선택을 바꾸는 것이 같은 차례에 일어났다.
  (1) 스마트 메일상자 저장: 사이드바에 줄을 넣으며 바로 고름 (2) 알림으로 열기: 목록을 채우며 바로 고름
  (3) 폴더 바꾸기: 골라진 줄이 사라져 표가 선택을 풀 때, 그 알림(selection didSet) 안에서 본문·대화를 비움.
  셋 다 선택·본문 바꾸기를 다음 차례(Task)로. 한 줄 선택일 때 동작할 메일은 목록 선택(selection)을 먼저 본다.

## 2026-11-07 여러 통을 읽음으로 바꾸면 아주 느리고 CPU가 100%를 넘음 (1.0.2)
- 증상: Exchange 계정에서 안 읽은 메일 여러 통을 골라 읽음/읽지 않음으로 바꾸면 한참 걸리고 CPU가 100%를 넘었다.
- 원인: (1) `toggleReadSelected`가 한 통마다 `PATCH /me/messages/{id}`를 보내고 응답을 기다린 뒤 다음 통으로 갔다 (수백 번 왕복).
  (2) 한 통마다 `messages`·`thread`·`threadCache`를 바꾸고 `updateBadge`·`updateMenu`를 불러, 목록·사이드바·메뉴가 통마다 다시 계산됐다.
  "모든 메시지를 읽음으로 표시"도 같았고, 바꾼 뒤 다음 쪽 링크(skip)를 따라가 안 읽은 메일을 건너뛸 수 있었다.
- 고침: `MailService.setRead(ids:read:)`. Graph는 `$batch`(20개씩, 묶음 안 429·503만 다시), IMAP은 폴더별 `UID STORE` 한 번,
  `AccountRouter`는 계정별로 나눠 넘긴다. `AppModel.setRead(ids:_:)`는 서버가 끝난 뒤 배열마다 한 번만 바꾸고 배지·메뉴도 한 번.
  모두 읽음은 첫 쪽을 다시 물어 묶어 바꾼다.
- 규칙: 여러 통에 하는 일은 서버에 묶어 보내고, 관찰되는 상태(@Observable 배열)는 복사본을 고쳐 한 번에 넣는다. 반복문 안에서 화면 상태를 바꾸지 않는다.

## 2026-11-07 실제 계정에서 여러 통을 골라 읽음으로 바꾸면 앱이 멈춤 (CPU 100%, 1.0.2)
- 증상: Exchange 계정에서 메일을 많이 골라 읽음 표시를 하자 앱이 응답하지 않았다. `sample`의 메인 스레드:
  `loadDetail → updateMenu → selectedIDs → conversationMessageIDs → MailMessage 복사`.
- 원인: `updateMenu`가 `messages.filter { selectedIDs.contains($0.id) }`로 메일마다 `selectedIDs`(계산 속성)를 다시 계산했다.
  `selectedIDs`는 대화별 보기에서 고른 줄마다 목록 전체를 훑고(`conversationMessageIDs`), 결과 배열에서 겹침도 처음부터 찾았다.
  수백 통이면 수억 번. 1.0.1부터 있던 문제이고, 읽음 표시를 바로 보이게 하면서 메뉴 갱신이 잦아져 드러났다.
- 고침: `expandRows`가 목록을 한 번 훑어 대화 → 메일 표를 만들고 Set으로 겹침을 거른다. `selectedMessages`로 고른 메일을 한 번에.
  `updateMenu`, 깃발 색, 대화 음소거, 도구 막대, 끌어 놓기, 메뉴 이름이 모두 이것을 쓴다.
- 규칙: 계산 속성을 `filter`·`map`의 클로저 안에서 부르지 않는다. 먼저 한 번 계산해 `Set`으로 만든 다음 쓴다.
  셀프 테스트에 2,000통(대화 400개)을 모두 골라 0.5초 안에 끝나는지 검사가 있다.

## 2026-11-15 규칙 편집 창에서 조건 줄을 빼면 앱이 꺼짐
- 증상: 설정 > 규칙 > 편집 창에서 글자를 넣던 조건(또는 동작·예외) 줄의 빼기(⊖)를 누르면 앱이 꺼졌다.
  크래시: `Array._checkSubscript` ← `Binding.subscript.getter` ← `SystemTextField.body` (메인 스레드, EXC_BREAKPOINT).
- 원인: `ForEach($form.conditions) { $c in TextField(text: $c.text) }`는 배열 위치(index)로 값을 읽는 바인딩을 만든다.
  줄을 지운 뒤 사라지는 입력 칸이 마지막으로 값을 한 번 더 읽을 때 그 위치가 배열 밖이라 꺼졌다.
- 고침: `ForEach(form.conditions) { c in … }`에 id로 찾는 바인딩을 넘긴다 (없으면 마지막 값). 스마트 메일상자 조건 줄도 같게 고쳤다.
- 규칙: 줄을 지울 수 있는 목록에서는 `ForEach($array)`를 쓰지 않는다. id로 찾는 바인딩을 쓴다.

## 2026-11-15 받는 사람이 수백 명인 메일을 열면 사이드바·목록이 비고 멈춘 것처럼 보였다

- 증상: Exchange 보관 폴더의 단체 초대 메일을 고르자 사이드바·목록·머리글이 비고 본문만 보였다. 클릭이 듣지 않았다.
- 원인: 머리글이 받는 사람·참조를 모두 FlowLayout에 늘어놓아 높이가 약 7,000pt가 됐다. 상세 열이 줄어들 수 없어
  창 전체 내용이 7,110pt로 커지고 가운데 맞춤되어 사이드바·목록 줄이 창 밖(위)으로 밀려났다. 앱은 멈추지 않았다(메인 스레드 한가함).
  AX 트리에서 사이드바 AXOutline frame이 h:7110, y:-3037이었다.
- 고침: `MessageHeader.recipientLine`이 처음 8명만 보이고 "외 N명"으로 펼친다. 펼치면 160pt 안에서 스크롤한다.
- 교훈: 상세 열 머리글의 길이를 정하는 내용(주소, 첨부, 막대)은 반드시 높이 상한을 둔다.
