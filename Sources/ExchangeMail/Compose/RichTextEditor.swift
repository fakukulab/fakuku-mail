import AppKit
import ExchangeMailKit
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// WKWebView(contentEditable) 기반 리치 텍스트 편집기. 작성 창과 서명 편집기가 같이 쓴다.
/// 결과는 HTML이고, 넣은 그림은 data: URI로 들어간다 (alt에 파일 이름을 담아 첨부 이름으로 쓴다).
@Observable
final class RichTextController: NSObject, WKNavigationDelegate {
    /// 편집기의 지금 HTML. 프로그램이 넣은 값과 사람이 고친 값 모두.
    /// 관찰하지 않는다 (아무 화면도 읽지 않는다): 관찰하면 글자를 칠 때마다 바뀐 값을 이전 값과 비교하는데,
    /// 수 MB 본문(큰 그림)에서 그 비교만 139ms가 걸려 입력이 늦어졌다 (측정: 4MB 본문, 수신 139ms → 0.01ms).
    @ObservationIgnored private(set) var html = ""
    /// 사람이 고쳤을 때만 불린다 (서명 편집기가 저장에 쓴다).
    @ObservationIgnored var onUserEdit: ((String) -> Void)?
    /// 프로그램이 넣은 값이든 사람이 고친 값이든 HTML이 바뀔 때마다 불린다 (본문 그림 수를 다시 셀 때).
    @ObservationIgnored var onAnyChange: (() -> Void)?
    /// 본문 입력 칸이 초점을 받을 때 (답장·전달에서 입력 언어를 맞출 때). 클릭이든 탭 키든 프로그램이든 불린다.
    @ObservationIgnored var onFocus: (() -> Void)?
    /// 편집기에 파일을 끌어다 놓았을 때 (S-017). 없으면 그림은 본문에 넣고 나머지는 무시한다 (서명 편집기).
    @ObservationIgnored var onFileDrop: (([URL]) -> Void)?

    @ObservationIgnored private(set) var webView: WKWebView?
    @ObservationIgnored private var pendingHTML: String?
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var pendingFocus = false
    /// 편집기의 기본 서체 (설정 > 서체 및 색상 > 메시지 서체)
    @ObservationIgnored private(set) var baseFont = MessageFont()

    /// 편집기 페이지. 기본 서체는 설정의 메시지 서체.
    static func editorPage(font: MessageFont) -> String {
        editorTemplate.replacingOccurrences(of: "body{font:14px -apple-system,'Apple SD Gothic Neo',sans-serif}",
                                            with: "body{\(font.css)}")
    }

    private static let editorTemplate = """
    <!doctype html><html><head><meta charset="utf-8"><style>
    :root{color-scheme:light dark}
    html,body{margin:0;height:100%}
    body{font:14px -apple-system,'Apple SD Gothic Neo',sans-serif}
    #editor{min-height:100%;padding:16px 20px;outline:none;box-sizing:border-box;word-wrap:break-word}
    img{max-width:100%;height:auto}
    blockquote[type=cite]{margin-left:0;padding-left:10px;border-left:2px solid #b4b4b4}
    </style></head><body><div id="editor" contenteditable="true"></div><script>
    const ed=document.getElementById('editor');
    function post(user){window.webkit.messageHandlers.change.postMessage({html:ed.innerHTML,user:user})}
    ed.addEventListener('input',e=>{
      post(true);
      if(e.inputType!=='insertFromPaste') return;
      // Rich clipboard selections may include WebKit blob URLs alongside formatted text.
      ed.querySelectorAll('img[src^="blob:"]').forEach(async image=>{
        const original=image.src;
        try{
          const response=await fetch(original);
          const src=await imageDataURL(await response.blob());
          if(ed.contains(image)&&image.src===original){image.src=src;post(true)}
        }catch{}
      });
    });
    // 탭 키: 본문에 탭 간격을 넣는다 (다음 입력 칸인 받는 사람으로 넘어가지 않게).
    // 목록 안이면 탭은 한 단계 들여쓰기, ⇧탭은 내어쓰기. 목록 밖의 ⇧탭은 그대로 둔다(제목 칸으로 돌아가기).
    ed.addEventListener('keydown',e=>{
      if(e.key!=='Tab'||e.metaKey||e.ctrlKey||e.altKey||e.isComposing) return;
      const s=window.getSelection();let n=s.rangeCount?s.getRangeAt(0).startContainer:null;let inList=false;
      while(n&&n!==ed){if(n.nodeName==='LI'){inList=true;break}n=n.parentNode}
      if(inList){e.preventDefault();document.execCommand('styleWithCSS',false,false);
        document.execCommand(e.shiftKey?'outdent':'indent');post(true);return}
      if(e.shiftKey) return;
      e.preventDefault();
      // WebKit은 탭 글자를 white-space:pre 꼬리표(Apple-tab-span)로 감싸 넣는다: 받는 쪽에서도 탭 간격으로 보인다.
      document.execCommand('insertText',false,'\t');post(true)});
    ed.addEventListener('focus',()=>window.webkit.messageHandlers.focus.postMessage(1));
    function setHTML(h){ed.innerHTML=h;post(false)}
    function cmd(c,v){document.execCommand('styleWithCSS',false,true);document.execCommand(c,false,v);post(true)}
    function fontSize(px){
      document.execCommand('styleWithCSS',false,false);
      document.execCommand('fontSize',false,'7');
      ed.querySelectorAll('font[size="7"]').forEach(f=>{f.removeAttribute('size');f.style.fontSize=px+'px'});
      post(true)}
    function insertHTML(h){ed.focus();document.execCommand('insertHTML',false,h);post(true)}
    function insertDroppedHTML(h,x,y){
      ed.focus();
      const range=document.caretRangeFromPoint(x,y);
      if(range&&ed.contains(range.startContainer)){
        const selection=window.getSelection();
        selection.removeAllRanges();selection.addRange(range);
      }
      insertHTML(h)
    }
    function imageDataURL(blob){
      return new Promise((resolve,reject)=>{
        const reader=new FileReader();
        reader.onload=()=>resolve(reader.result);reader.onerror=reject;
        reader.readAsDataURL(blob)
      })
    }
    // Save image bytes in the draft instead of relying on WebKit's temporary paste URLs.
    ed.addEventListener('paste',e=>{
      const files=Array.from(e.clipboardData.files);
      if(!files.length||files.some(f=>!f.type.startsWith('image/'))) return;
      const html=e.clipboardData.getData('text/html');
      if(html){
        const fragment=document.createElement('template');
        fragment.innerHTML=html;
        if(fragment.content.textContent.trim()||fragment.content.querySelectorAll('img').length>files.length) return;
      }
      e.preventDefault();
      const selection=window.getSelection();
      const range=selection.rangeCount?selection.getRangeAt(0).cloneRange():null;
      Promise.all(files.map(async file=>[await imageDataURL(file),file.name])).then(images=>{
        const markup=images.map(([src,name])=>{
          const image=document.createElement('img');
          image.src=src;image.alt=name;
          return image.outerHTML
        }).join('');
        if(range&&ed.contains(range.commonAncestorContainer)){
          selection.removeAllRanges();selection.addRange(range);
        }
        insertHTML(markup)
      }).catch(()=>{});
    });
    function insertPlain(t){ed.focus();document.execCommand('insertText',false,t);post(true)}
    function appendHTML(h){ed.insertAdjacentHTML('beforeend',h);post(true)}
    function replaceSignature(h){
      const old=ed.querySelectorAll('[data-signature]');
      const anchor=old.length?old[0]:null;
      if(h){
        const t=document.createElement('div');t.innerHTML=h;const n=t.firstElementChild;
        if(anchor){anchor.replaceWith(n)}
        else{const q=ed.querySelector('[data-quote]');if(q){q.before(n)}else{ed.appendChild(n)}}
      }else if(anchor){anchor.remove()}
      old.forEach((e,i)=>{if(i>0)e.remove()});
      post(true)}
    function quoteMore(){document.execCommand('styleWithCSS',false,false);document.execCommand('indent');
      const s=window.getSelection();if(s.rangeCount){let n=s.getRangeAt(0).startContainer;
        while(n&&n!==ed){if(n.nodeName==='BLOCKQUOTE'){n.setAttribute('type','cite');n.removeAttribute('style');break}n=n.parentNode}}
      post(true)}
    function setSpellcheck(on){ed.spellcheck=on}
    function setBaseFont(fam,px){document.body.style.fontFamily=fam;document.body.style.fontSize=px+'px'}
    // 고른 글이 없으면 서명과 인용문을 뺀 본문을 고른다 (Siri로 글쓰기가 다룰 글).
    function selectForWriting(){
      const s=window.getSelection();
      if(s.rangeCount&&!s.isCollapsed&&ed.contains(s.anchorNode)) return;
      const r=document.createRange();r.selectNodeContents(ed);
      const stop=ed.querySelector('[data-signature],[data-quote]');
      if(stop){r.setEndBefore(stop)}
      s.removeAllRanges();s.addRange(r);ed.focus()}
    function focusStart(){const r=document.createRange();r.setStart(ed,0);r.collapse(true);
      const s=window.getSelection();s.removeAllRanges();s.addRange(r);ed.focus()}
    </script></body></html>
    """

    func makeWebView() -> WKWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        config.userContentController.add(ScriptProxy(self), name: "change")
        config.userContentController.add(ScriptProxy(self), name: "focus")
        // Siri로 글쓰기 (Apple Intelligence 글쓰기 도구): 고쳐 쓰기, 교정, 요약, 말투 바꾸기를 편집기 안에서 한다.
        config.writingToolsBehavior = .complete
        let wv = WKWebView(frame: .zero, configuration: config)
        // 웹 편집기는 끌어다 놓은 파일을 file:// 링크나 그림으로 넣어 버린다. 드래그 등록을 풀어
        // 드롭이 SwiftUI의 .dropDestination으로 가게 하고, 앱이 첨부로 받는다 (S-017).
        wv.unregisterDraggedTypes()
        wv.navigationDelegate = self
        wv.setValue(false, forKey: "drawsBackground")
        baseFont = .current
        wv.loadHTMLString(Self.editorPage(font: baseFont), baseURL: nil)
        webView = wv
        return wv
    }

    /// 편집기 영역에 놓은 파일. 작성 창은 첨부로, 서명 편집기는 그림만 본문에 넣는다.
    func dropped(_ urls: [URL]) {
        if let onFileDrop {
            onFileDrop(urls)
        } else {
            for url in urls where UTTypeLookup.isImage(url) { insertImage(url: url) }
        }
    }

    fileprivate func receive(html newHTML: String, user: Bool) {
        html = newHTML
        onAnyChange?()
        if user { onUserEdit?(newHTML) }
    }

    /// 편집기 웹 프로세스가 꺼지면(메모리 부족, WebKit 오류) 본문 칸은 보이기만 하고 글자를 받지 않는다.
    /// 그대로 두면 앱을 다시 켜야만 다시 쓸 수 있었다. 마지막 본문으로 편집기를 다시 띄우고, 쓰던 중이면 초점도 돌려준다.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let wasFocused = webView.window?.firstResponder === webView
        NSLog("FAKUKUMail editor web process terminated; reloading (%d bytes, focused: %d)", html.utf8.count, wasFocused ? 1 : 0)
        ready = false
        pendingHTML = html
        pendingFocus = pendingFocus || wasFocused
        webView.loadHTMLString(Self.editorPage(font: baseFont), baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        webView.unregisterDraggedTypes()
        js("setBaseFont(\(literal(baseFont.cssFamily)),\(baseFont.size))")
        js("setSpellcheck(\(spellcheck))")
        if let p = pendingHTML {
            pendingHTML = nil
            setHTML(p)
        }
        if pendingFocus {
            pendingFocus = false
            focusStart()
        }
    }

    // MARK: 명령

    private func js(_ s: String) {
        webView?.evaluateJavaScript(s, completionHandler: nil)
    }

    /// Swift 문자열을 JavaScript 문자열 리터럴로.
    private func literal(_ s: String) -> String {
        (try? JSONEncoder().encode(s)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    func setHTML(_ h: String) {
        html = h
        guard ready else { pendingHTML = h; return }
        js("setHTML(\(literal(h)))")
    }

    func command(_ name: String, _ value: String? = nil) {
        js("cmd(\(literal(name)), \(value.map(literal) ?? "null"))")
    }

    func setFontFamily(_ family: String) { command("fontName", family) }

    /// 설정에서 메시지 서체를 바꾸면 열린 편집기의 기본 서체도 바꾼다 (사람이 고른 글자 서체는 그대로)
    func setBaseFont(_ font: MessageFont) {
        guard font != baseFont else { return }
        baseFont = font
        guard ready else { return }   // 아직 페이지를 읽는 중이면 makeWebView가 넣은 서체가 쓰인다
        js("setBaseFont(\(literal(font.cssFamily)),\(font.size))")
    }

    /// 설정 > 작성 > 맞춤법 검사. 편집기가 아직 안 떴으면 뜰 때 건다.
    @ObservationIgnored var spellcheck = true {
        didSet { if ready { js("setSpellcheck(\(spellcheck))") } }
    }

    /// Siri로 글쓰기: 고른 글(없으면 서명·인용문 앞까지의 본문)에 macOS 글쓰기 도구를 연다.
    /// Apple Intelligence가 꺼져 있으면 아무 일도 일어나지 않는다.
    func showWritingTools() {
        guard let webView else { return }
        webView.window?.makeFirstResponder(webView)
        webView.evaluateJavaScript("selectForWriting()") { _, _ in
            MainActor.assumeIsolated {
                _ = NSApp.sendAction(#selector(NSResponder.showWritingTools(_:)), to: nil, from: webView)
            }
        }
    }

    // 포맷 메뉴 (M17)
    func indent() { command("indent") }
    func outdent() { command("outdent") }
    /// 인용 단계 늘리기: 고른 문단을 인용(blockquote type=cite)으로 한 단계 더 감싼다.
    func quoteMore() { js("quoteMore()") }
    /// 인용 단계 줄이기
    func quoteLess() { command("outdent") }
    func setFontSize(_ px: Int) { js("fontSize(\(px))") }

    func setColor(_ color: NSColor) {
        // 시스템 색(labelColor 등)은 RGB 값이 없으므로 sRGB로 바꾼 뒤 읽는다. 실패하면 검정.
        let c = color.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        let hex = String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
        command("foreColor", hex)
    }

    func replaceSignature(blockHTML: String) { js("replaceSignature(\(literal(blockHTML)))") }
    /// 커서를 본문 맨 앞에 둔다 (답장할 때). 편집기가 아직 준비 중이면 준비된 뒤에.
    func focusStart() {
        guard ready else { pendingFocus = true; return }
        webView?.window?.makeFirstResponder(webView)
        js("focusStart()")
    }

    func insertLink(_ url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != "https://" else { return }
        command("createLink", trimmed)
    }

    /// 그림 넣기: data: URI로 넣고 파일 이름은 alt에 둔다 → 보낼 때 첨부 이름이 된다.
    func insertImage(url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        insertImage(data, name: url.lastPathComponent)
    }

    /// ImageIO identifies the actual bytes so file extensions and pasteboard types cannot mislabel them.
    @discardableResult
    func insertImage(_ data: Data, name: String, at point: CGPoint? = nil) -> Bool {
        guard let markup = Self.imageHTML(data, name: name) else { return false }
        if let point {
            webView?.window?.makeFirstResponder(webView)
            js("insertDroppedHTML(\(literal(markup)),\(point.x),\(point.y))")
        } else {
            insertHTML(markup)
        }
        return true
    }

    static func imageHTML(_ data: Data, name: String) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source),
              let type = UTType(identifier as String) else { return nil }
        let imageData: Data
        let imageType: UTType
        let supportedTypes: [UTType] = [.png, .jpeg, .gif, .webP]
        if supportedTypes.contains(type) {
            imageData = data
            imageType = type
        } else {
            // AppKit drags commonly provide TIFF. Embed a PNG for mail clients to display.
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { return nil }
            imageData = png
            imageType = .png
        }
        let path = name as NSString
        let currentType = UTType(filenameExtension: path.pathExtension)
        let base = path.deletingPathExtension
        let filename = currentType == imageType ? name : "\(base.isEmpty ? "image" : base).\(imageType.preferredFilenameExtension ?? "png")"
        let alt = HTMLAttr.escape(filename.precomposedStringWithCanonicalMapping)
        return "<img src=\"data:\(imageType.preferredMIMEType ?? "image/png");base64,\(imageData.base64EncodedString())\" alt=\"\(alt)\" style=\"max-width:100%\">"
    }

    func insertHTML(_ h: String) { js("insertHTML(\(literal(h)))") }

    // MARK: 편집 메뉴 (맥 Mail)

    /// 클립보드의 글 (서식 없이)
    private var clipboardText: String? {
        NSPasteboard.general.string(forType: .string).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// 인용문으로 붙여넣기 (⇧⌘V): 클립보드의 글을 인용 막대가 있는 단락으로
    func pasteAsQuotation() {
        guard let text = clipboardText else { return }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            .map { HTMLAttr.escape($0) }.joined(separator: "<br>")
        insertHTML("<blockquote type=\"cite\">\(lines)</blockquote><div><br></div>")
    }

    /// 붙여넣고 스타일 일치 (⌥⇧⌘V): 클립보드의 글만, 커서 자리의 서체로
    func pasteMatchingStyle() {
        guard let text = clipboardText else { return }
        js("insertPlain(\(literal(text)))")
    }

    /// 본문 끝에 덧붙인다 (선택 메시지 추가)
    func appendHTML(_ h: String) { js("appendHTML(\(literal(h)))") }

    /// 링크 추가… (⌘K): 주소를 묻고 고른 글자에 건다
    func promptLink() {
        let alert = NSAlert()
        alert.messageText = L("링크 넣기")
        alert.informativeText = L("고른 글자에 연결할 주소를 넣으세요.")
        alert.addButton(withTitle: L("넣기"))
        alert.addButton(withTitle: L("취소"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = "https://"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn { insertLink(field.stringValue) }
    }
}

/// WKUserContentController는 핸들러를 강하게 잡는다. 컨트롤러가 풀리도록 약한 참조로 넘긴다.
private final class ScriptProxy: NSObject, WKScriptMessageHandler {
    weak var target: RichTextController?

    init(_ target: RichTextController) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "focus" {
            target?.onFocus?()
            return
        }
        guard let body = message.body as? [String: Any], let html = body["html"] as? String else { return }
        target?.receive(html: html, user: (body["user"] as? Bool) ?? true)
    }
}

enum UTTypeLookup {
    static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }

}

enum HTMLAttr {
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}

struct RichTextEditor: NSViewRepresentable {
    let controller: RichTextController
    // 설정 > 서체 및 색상 > 메시지 서체: 바꾸면 열린 편집기에도 바로 (updateNSView가 다시 불린다)
    @AppStorage(Prefs.bodyFontFamily) private var family = ""
    @AppStorage(Prefs.bodyFontSize) private var size = 14

    func makeNSView(context: Context) -> WKWebView { controller.makeWebView() }
    func updateNSView(_ nsView: WKWebView, context: Context) {
        controller.setBaseFont(.current)
    }
}

/// 글꼴·크기·색·굵게·정렬·목록·링크·그림 도구 막대 (작성 창과 서명 편집기 공용).
struct FormatToolbar: View {
    let controller: RichTextController
    /// 서식 막대에 Siri로 글쓰기 단추를 둘지 (작성 창은 창 도구 막대에 둔다)
    var showsWritingTools = true
    /// 처음에는 설정의 메시지 서체를 보인다 (빈 문자열 = 시스템 서체)
    @State private var family = MessageFont.current.family
    @State private var size = MessageFont.current.size
    @State private var color = Color.primary

    private let families = NSFontManager.shared.availableFontFamilies
    private let sizes = [10, 11, 12, 13, 14, 16, 18, 20, 24, 28, 32, 40]

    var body: some View {
        HStack(spacing: Space.sm) {
            Menu {
                ForEach(families, id: \.self) { f in
                    Button(f) {
                        family = f
                        controller.setFontFamily(f)
                    }
                }
            } label: {
                Text(family.isEmpty ? L("시스템 서체") : family).lineLimit(1)
            }
            .menuStyle(.button)
            .fixedSize()
            .help(L("글꼴"))

            Picker(L("크기"), selection: $size) {
                ForEach(Array(Set(sizes + [size])).sorted(), id: \.self) { Text("\($0)").tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .help(L("글자 크기"))
            .onChange(of: size) { _, v in controller.setFontSize(v) }

            ColorPicker(L("글자 색"), selection: $color, supportsOpacity: false)
                .labelsHidden()
                .help(L("글자 색"))
                .onChange(of: color) { _, v in controller.setColor(NSColor(v)) }

            Divider().frame(height: Space.lg)
            ControlGroup {
                button("bold", L("굵게"), "bold")
                button("italic", L("기울임"), "italic")
                button("underline", L("밑줄"), "underline")
            }
            .fixedSize()
            ControlGroup {
                button("text.alignleft", L("왼쪽 정렬"), "justifyLeft")
                button("text.aligncenter", L("가운데 정렬"), "justifyCenter")
                button("text.alignright", L("오른쪽 정렬"), "justifyRight")
            }
            .fixedSize()
            button("list.bullet", L("글머리 기호 목록"), "insertUnorderedList")
            Button(L("링크"), systemImage: "link") { addLink() }
                .labelStyle(.iconOnly)
                .help(L("링크 넣기"))
            Button(L("그림"), systemImage: "photo") { pickImage() }
                .labelStyle(.iconOnly)
                .help(L("그림 넣기"))
            if showsWritingTools {
                Button(L("Siri로 글쓰기"), systemImage: "siri") { controller.showWritingTools() }
                    .labelStyle(.iconOnly)
                    .help(L("Siri로 글쓰기"))
            }
            Spacer(minLength: 0)
        }
        .controlSize(.small)
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
    }

    private func button(_ symbol: String, _ title: String, _ command: String) -> some View {
        Button(title, systemImage: symbol) { controller.command(command) }
            .labelStyle(.iconOnly)
            .help(title)
    }

    private func pickImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { panel.urls.forEach { controller.insertImage(url: $0) } }
    }

    private func addLink() { controller.promptLink() }
}

/// 앞에 있는 작성 창의 편집기. 포맷 메뉴가 이 편집기에 동작한다 (M17).
nonisolated struct RichTextEditorKey: FocusedValueKey {
    typealias Value = RichTextController
}

extension FocusedValues {
    nonisolated var richTextEditor: RichTextController? {
        get { self[RichTextEditorKey.self] }
        set { self[RichTextEditorKey.self] = newValue }
    }
    /// 앞에 있는 작성 창. 편집 > 첨부 파일이 쓴다.
    nonisolated var composeModel: ComposeModel? {
        get { self[ComposeModelKey.self] }
        set { self[ComposeModelKey.self] = newValue }
    }
}

nonisolated struct ComposeModelKey: FocusedValueKey {
    typealias Value = ComposeModel
}
