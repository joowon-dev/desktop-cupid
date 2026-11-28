// Desktop Cupid — macOS 셸.
//
// 쪽지·친구·서버·화살·활은 전부 web/ 안의 JS 다. 이 파일은 그것들이 못 하는 것만 한다:
//   · 주 화면 전체를 덮는 투명 창. 렌더러가 알려 준 네모들(꽂힌 화살·활·카드) 위에서만 마우스를 받고
//     나머지는 밑의 앱으로 통과시킨다
//   · 글을 쓸 때만 키보드를 받고, 다 쓰면 쓰던 앱에 포커스를 돌려준다
//   · 복구 코드(비밀 열쇠)를 키체인에
//   · 메뉴 막대, 자동 업데이트, 제거
//
// 바탕화면 트리(../desktop-tree)의 셸과 골격이 같다. 다른 것: 창이 화면 전체이고, 마우스를 셸이 가로채지 않고
// 웹뷰로 그대로 보낸다(카드에 단추와 글 칸이 있어서). 권한은 필요 없다.

import AppKit
import notify
import Security
import ServiceManagement
import WebKit

// MARK: - 상수

private let stateKey = "state"
private let webScheme = "cupid"
private let keychainService = "dev.joowonkoh.desktop-cupid"
private let keychainAccount = "secret"

private let releaseAPI = "https://api.github.com/repos/joowon-dev/desktop-cupid/releases/latest"
private let releasePage = "https://joowonkoh.com/playground/desktop-cupid"
private let macAssetSuffix = "-mac.zip"
private let updateCheckInterval: TimeInterval = 24 * 60 * 60
private let firstUpdateCheckDelay: TimeInterval = 20
/// 마우스 자리를 보는 간격. 네모 위에 올라왔다·나갔다가 바뀔 때만 창의 통과를 바꾼다.
private let pointerInterval: TimeInterval = 1.0 / 30

private let debugging = ProcessInfo.processInfo.environment["CUPID_DEBUG"] != nil

func debugLog(_ text: String) {
    guard debugging else { return }
    let stamp = String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
    FileHandle.standardError.write("[cupid \(stamp)] \(text)\n".data(using: .utf8)!)
}

/// 값을 JS 리터럴로 만든다. **손으로 따옴표를 붙이지 않는다.**
func jsLiteral(_ value: Any) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]),
          let text = String(data: data, encoding: .utf8) else { return "null" }
    return text
}

/// "v1.10.0" 이 "1.9.0" 보다 높다. 문자열로 비교하면 거꾸로 나온다.
func isNewerVersion(_ candidate: String, than current: String) -> Bool {
    func parts(_ text: String) -> [Int] {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            .split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
    }
    let a = parts(candidate), b = parts(current)
    for i in 0..<max(a.count, b.count) {
        let x = i < a.count ? a[i] : 0
        let y = i < b.count ? b[i] : 0
        if x != y { return x > y }
    }
    return false
}

@discardableResult
private func run(_ tool: String, _ arguments: [String]) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return -1 }
    process.waitUntilExit()
    return process.terminationStatus
}

// MARK: - 키체인

/// 비밀 열쇠 하나만 둔다. 이것이 곧 복구 코드다 — UserDefaults 에 두면 아무 앱이나 읽는다.
enum Keychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: keychainService,
         kSecAttrAccount as String: keychainAccount]
    }

    static func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String?) {
        SecItemDelete(query as CFDictionary)
        guard let value, let data = value.data(using: .utf8) else { return }
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(q as CFDictionary, nil)
        debugLog("키체인 저장 \(status)")
    }
}

// MARK: - 창

/// 화살이 사는 창. 평소에는 키 창이 되지 않는다(쓰던 앱의 포커스를 뺏지 않는다) — 글을 쓸 때만 된다.
final class CupidPanel: NSPanel {
    var wantsKey = false
    override var canBecomeKey: Bool { wantsKey }
    override var canBecomeMain: Bool { false }
}

/// file:// 로 열면 ES 모듈 import 가 막힌다. 커스텀 스킴으로 번들 Resources/web 을 내준다.
final class WebAssetHandler: NSObject, WKURLSchemeHandler {
    private let root: URL
    init(root: URL) { self.root = root }

    private static let mimeTypes = [
        "html": "text/html", "js": "text/javascript", "css": "text/css", "json": "application/json", "png": "image/png",
        "svg": "image/svg+xml",
    ]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let file = root.appendingPathComponent(url.path).standardized
        // 번들 밖으로 나가는 경로는 거절한다.
        guard file.path.hasPrefix(root.path), let body = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let mime = Self.mimeTypes[file.pathExtension] ?? "application/octet-stream"
        task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: body.count, textEncodingName: "utf-8"))
        task.didReceive(body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

// MARK: - 앱

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, WKScriptMessageHandler {
    private var window: CupidPanel!
    private var webView: WKWebView!
    private var statusItem: NSStatusItem!

    /// 렌더러가 알려 준 메뉴의 재료(이름·친구·소리·숨김·안 읽은 수·연결).
    private var menuState: [String: Any] = [:]
    /// 마우스를 받을 네모들(웹 좌표: 창의 왼쪽 위가 원점).
    private var hits: [CGRect] = []
    /// 활을 끄는 중 — 마우스가 어디에 있든 놓칠 때까지 받는다.
    private var capturing = false
    /// 글을 쓰는 동안 키보드를 받기 전에 맨 앞에 있던 앱. 다 쓰면 돌려준다.
    private var previousApp: NSRunningApplication?

    private var updateVersion: String?
    private var updateAsset: URL?
    private var updateNote: String?
    private var updating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildWindow()
        buildStatusItem()
        if debugging { registerDebugTriggers() }

        let timer = Timer(timeInterval: pointerInterval, repeats: true) { [weak self] _ in self?.checkPointer() }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.place() }
        // Dock 을 옮기거나 자동 숨김을 바꾸면 화면 크기는 그대로인데 「안쪽」이 달라진다. 싸게 가끔 본다.
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.place() }
        // 잠자기에서 깨면 실시간 연결이 끊겨 있을 수 있다 — 렌더러에게 다시 물어보라고 한다.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.call("__cupidMenu", "refresh") }
        scheduleUpdateChecks()
    }

    // MARK: 창

    /// NSScreen.main 은 「키 윈도우가 있는 화면」이라 엉뚱한 모니터를 집는다 — 전역 좌표 원점인 쪽이 주 화면이다.
    static var primaryScreen: NSScreen {
        NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.screens.first ?? NSScreen.main!
    }

    private var lastRoom = ""

    private func place() {
        let screen = Self.primaryScreen
        if window.frame != screen.frame { window.setFrame(screen.frame, display: true) }
        // 메뉴 막대와 Dock 을 뺀 자리를 웹 좌표로. 화살은 여기 안에만 꽂히고 활도 여기 바닥에 선다.
        let inner = screen.visibleFrame, outer = screen.frame
        let room: [String: Any] = ["x": Double(inner.minX - outer.minX), "y": Double(outer.maxY - inner.maxY),
                                   "w": Double(inner.width), "h": Double(inner.height)]
        let text = jsLiteral(room)
        if text != lastRoom {
            lastRoom = text
            call("__cupidRoom", room)
            debugLog("자리 \(text)")
        }
    }

    private func buildWindow() {
        window = CupidPanel(contentRect: Self.primaryScreen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true // 화살·활·카드 위에 올라왔을 때만 잠깐 푼다(checkPointer)
        window.acceptsMouseMovedEvents = true
        window.hidesOnDeactivate = false
        window.isFloatingPanel = true
        window.level = .init(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isReleasedWhenClosed = false

        let config = WKWebViewConfiguration()
        let web = Bundle.main.resourceURL!.appendingPathComponent("web")
        config.setURLSchemeHandler(WebAssetHandler(root: web), forURLScheme: webScheme)
        config.mediaTypesRequiringUserActionForPlayback = [] // 「퍽」 소리
        config.userContentController.add(self, name: "cupid")
        config.userContentController.addUserScript(
            WKUserScript(source: bridgeScript(), injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )

        webView = WKWebView(frame: window.contentView!.bounds, configuration: config)
        webView.autoresizingMask = [.width, .height]
        webView.setValue(false, forKey: "drawsBackground") // 웹뷰 배경을 지워야 창의 투명이 산다
        if debugging, #available(macOS 13.3, *) { webView.isInspectable = true }
        webView.load(URLRequest(url: URL(string: "\(webScheme)://app/renderer/index.html")!))

        window.contentView?.addSubview(webView)
        window.orderFrontRegardless() // 포커스는 가져가지 않는다
    }

    private func savedStateLiteral() -> String {
        guard let text = UserDefaults.standard.string(forKey: stateKey),
              let data = text.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) else { return "null" }
        return jsLiteral(value)
    }

    private func bridgeScript() -> String {
        let secret: Any = Keychain.read() ?? NSNull()
        return """
        (() => {
          const post = (m) => window.webkit.messageHandlers.cupid.postMessage(m)
          const hook = (name) => (handler) => { window[name] = handler }
          let secret = \(jsLiteral(secret))
          window.sneaky = {
            platform: 'mac',
            getSecret: () => Promise.resolve(secret),
            setSecret: (s) => { secret = s ?? null; post({ type: 'secret', value: secret }) },
            getState: () => Promise.resolve(\(savedStateLiteral())),
            saveState: (s) => post({ type: 'state', json: JSON.stringify(s) }),
            setHits: (list) => post({ type: 'hits', list: list.map((r) => ({ x: +r.x, y: +r.y, w: +r.w, h: +r.h })) }),
            setKeyboard: (on) => post({ type: 'keyboard', on: !!on }),
            capture: (on) => post({ type: 'capture', on: !!on }),
            setMenu: (m) => post({ type: 'menu', menu: JSON.parse(JSON.stringify(m)) }),
            copy: (text) => post({ type: 'copy', text: String(text) }),
            ready: () => post({ type: 'ready' }),
            onRoom: hook('__cupidRoom'),
            onMenu: hook('__cupidMenu'),
          }
          window.addEventListener('error', (e) => post({ type: 'log', text: `${e.message} (${e.filename}:${e.lineno})` }))
          window.addEventListener('unhandledrejection', (e) => post({ type: 'log', text: `reject ${e.reason}` }))
          console.error = (...args) => post({ type: 'log', text: args.join(' ') })
        })()
        """
    }

    private func call(_ name: String, _ arguments: Any...) {
        let list = arguments.map(jsLiteral).joined(separator: ", ")
        webView?.evaluateJavaScript("window.\(name) && window.\(name)(\(list))")
    }

    // MARK: 마우스

    private func mouseInWindow() -> CGPoint? {
        let frame = window.frame
        let mouse = NSEvent.mouseLocation
        guard frame.contains(mouse) else { return nil }
        return CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y)
    }

    private func checkPointer() {
        let over = mouseInWindow().map { at in hits.contains { $0.contains(at) } } ?? false
        // 끄는 중이거나 단추를 누른 채로 받고 있었으면 놓을 때까지 계속 받는다 — 도중에 끊으면 드래그가 밑의 앱으로 샌다.
        let holding = !window.ignoresMouseEvents && NSEvent.pressedMouseButtons != 0
        let accept = capturing || over || holding
        if window.ignoresMouseEvents == accept { window.ignoresMouseEvents = !accept }
    }

    // MARK: 키보드

    private func setKeyboard(_ on: Bool) {
        if on {
            if !window.isKeyWindow {
                let front = NSWorkspace.shared.frontmostApplication
                if front?.processIdentifier != getpid() { previousApp = front }
            }
            window.wantsKey = true
            // 한글 입력기가 붙으려면 앱이 앞에 나와야 한다.
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(webView)
        } else {
            window.wantsKey = false
            window.resignKey()
            window.orderFrontRegardless()
            previousApp?.activate()
            previousApp = nil
        }
        debugLog("키보드 \(on)")
    }

    // MARK: 메뉴바

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let path = Bundle.main.path(forResource: "tray", ofType: "png"), let image = NSImage(contentsOfFile: path) {
            image.isTemplate = true
            image.size = NSSize(width: 20, height: 20)
            statusItem.button?.image = image
            statusItem.button?.imagePosition = .imageLeft
        } else {
            statusItem.button?.title = "🏹"
        }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    private func refreshStatusTitle() {
        let unread = (menuState["unread"] as? NSNumber)?.intValue ?? 0
        let hasImage = statusItem.button?.image != nil
        let count = unread > 0 ? " \(unread)" : ""
        statusItem.button?.title = hasImage ? count : "🏹\(count)"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector? = nil, checked: Bool = false, to target: NSMenu? = nil, value: Any? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = action != nil
            item.state = checked ? .on : .off
            item.representedObject = value
            (target ?? menu).addItem(item)
        }
        func flag(_ key: String) -> Bool { menuState[key] as? Bool ?? false }

        let registered = flag("registered")
        if registered {
            let name = menuState["name"] as? String ?? ""
            add("\(name) · \(flag("online") ? "이어져 있어요" : "서버에 안 이어져 있어요")")
            let unread = (menuState["unread"] as? NSNumber)?.intValue ?? 0
            if unread > 0 { add("꽂혀 있는 화살 \(unread)개 — 눌러서 열어요") }
            menu.addItem(.separator())

            let shoot = NSMenuItem(title: "💘 쪽지 쏘기", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.autoenablesItems = false
            let friends = menuState["friends"] as? [[String: Any]] ?? []
            if friends.isEmpty { add("친구를 먼저 추가해요", to: sub) }
            for friend in friends {
                add(friend["name"] as? String ?? "?", #selector(menuAction(_:)), to: sub, value: ["shoot", friend["id"] ?? ""])
            }
            shoot.submenu = sub
            menu.addItem(shoot)
            add("친구 · 내 코드…", #selector(menuAction(_:)), value: ["friends"])
        } else {
            add("시작하기…", #selector(menuAction(_:)), value: ["friends"])
        }

        if let updateVersion {
            menu.addItem(.separator())
            add(updateNote ?? "새 버전 \(updateVersion) 설치", updating ? nil : #selector(installUpdate))
        }
        menu.addItem(.separator())
        add("소리", #selector(menuAction(_:)), checked: flag("sound"), value: ["sound"])
        add("화살 숨기기", #selector(menuAction(_:)), checked: flag("hidden"), value: ["hidden"])
        add(registered ? "복구 코드…" : "복구 코드로 돌아가기…", #selector(menuAction(_:)), value: ["recovery"])
        menu.addItem(.separator())
        add("로그인할 때 켜기", #selector(toggleLoginItem), checked: SMAppService.mainApp.status == .enabled)
        if registered { add("계정 지우기…", #selector(menuAction(_:)), value: ["delete"]) }
        add("바탕화면 큐피트 제거…", #selector(uninstall))
        menu.addItem(.separator())
        add("버전 \(currentVersion)")
        menu.addItem(NSMenuItem(title: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func menuAction(_ item: NSMenuItem) {
        guard let parts = item.representedObject as? [Any], let action = parts.first as? String else { return }
        if parts.count > 1 { call("__cupidMenu", action, parts[1]) } else { call("__cupidMenu", action) }
    }

    @objc private func toggleLoginItem() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            debugLog("로그인 항목 실패 \(error)")
        }
    }

    // MARK: 제거

    @objc private func uninstall() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "바탕화면 큐피트를 제거할까요?"
        alert.informativeText = "앱을 휴지통으로 옮기고, 이 컴퓨터의 설정과 로그인 항목, 키체인의 복구 코드를 지웁니다.\n\n" +
            "서버의 계정과 친구는 남아요 — 다시 깔고 복구 코드를 넣으면 돌아옵니다. 복구 코드를 챙겨 두셨나요?"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "제거")
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let id = Bundle.main.bundleIdentifier ?? "dev.joowonkoh.desktop-cupid"
        let home = FileManager.default.homeDirectoryForCurrentUser
        let leftovers = ["Library/WebKit/\(id)", "Library/Caches/\(id)", "Library/HTTPStorages/\(id)",
                         "Library/Saved Application State/\(id).savedState"].map { home.appendingPathComponent($0) }
        try? SMAppService.mainApp.unregister()
        UserDefaults.standard.removePersistentDomain(forName: id)
        UserDefaults.standard.synchronize()
        for url in leftovers { try? FileManager.default.removeItem(at: url) }
        Keychain.write(nil)
        try? FileManager.default.trashItem(at: Bundle.main.bundleURL, resultingItemURL: nil)
        NSApp.terminate(nil)
    }

    // MARK: 업데이트 (바탕화면 트리와 같다)

    private var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    private func scheduleUpdateChecks() {
        Timer.scheduledTimer(withTimeInterval: firstUpdateCheckDelay, repeats: false) { [weak self] _ in self?.checkForUpdate() }
        Timer.scheduledTimer(withTimeInterval: updateCheckInterval, repeats: true) { [weak self] _ in self?.checkForUpdate() }
    }

    private func checkForUpdate() {
        guard var request = URL(string: releaseAPI).map({ URLRequest(url: $0) }) else { return }
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let self, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else { return }
            let assets = json["assets"] as? [[String: Any]] ?? []
            let zip = assets.first { ($0["name"] as? String)?.hasSuffix(macAssetSuffix) == true }
            let url = (zip?["browser_download_url"] as? String).flatMap(URL.init(string:))
            DispatchQueue.main.async {
                guard isNewerVersion(tag, than: self.currentVersion) else { return }
                self.updateVersion = tag
                self.updateAsset = url
            }
        }.resume()
    }

    @objc private func installUpdate() {
        guard !updating else { return }
        guard let asset = updateAsset else { return openReleasePage() }
        updating = true
        updateNote = "내려받는 중…"
        URLSession.shared.downloadTask(with: asset) { [weak self] location, _, error in
            guard let self else { return }
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("desktop-cupid-update-\(UUID().uuidString)")
            let zip = work.appendingPathComponent("app.zip")
            guard let location, error == nil,
                  (try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)) != nil,
                  (try? FileManager.default.moveItem(at: location, to: zip)) != nil
            else {
                DispatchQueue.main.async { self.updateFailed() }
                return
            }
            DispatchQueue.main.async { self.swapIn(zip: zip, work: work) }
        }.resume()
    }

    private func swapIn(zip: URL, work: URL) {
        updateNote = "설치하는 중…"
        let unpacked = work.appendingPathComponent("unpacked")
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path]) == 0,
              let newApp = (try? FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil))?
                  .first(where: { $0.pathExtension == "app" })
        else { return updateFailed() }
        // 받은 것이 애플이 검증한 우리 앱인지 본다 — 복구 코드를 읽는 앱 자리에 남의 것을 넣는 일은 없어야 한다.
        guard run("/usr/sbin/spctl", ["--assess", "--type", "execute", newApp.path]) == 0,
              let id = Bundle(url: newApp)?.bundleIdentifier, id == Bundle.main.bundleIdentifier
        else { return updateFailed() }
        let target = Bundle.main.bundleURL
        do {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: newApp)
        } catch {
            return updateFailed()
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: target, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private func updateFailed() {
        updating = false
        updateNote = "직접 받기"
        openReleasePage()
    }

    private func openReleasePage() {
        if let url = URL(string: releasePage) { NSWorkspace.shared.open(url) }
    }

    // MARK: 디버그

    /// notifyutil -p cupid.eval — CUPID_EVAL 이 가리키는 파일의 JS 를 렌더러에서 돌리고 결과를 적는다.
    private func registerDebugTriggers() {
        var token: Int32 = 0
        notify_register_dispatch("cupid.eval", &token, .main) { [weak self] _ in
            guard let path = ProcessInfo.processInfo.environment["CUPID_EVAL"],
                  let code = try? String(contentsOfFile: path, encoding: .utf8) else { return }
            self?.webView.evaluateJavaScript(code) { result, error in
                debugLog("eval → \(result.map { "\($0)" } ?? "-") \(error.map { "\($0)" } ?? "")")
            }
        }
    }

    // MARK: 렌더러에서 오는 것

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        switch body["type"] as? String {
        case "log":
            if let text = body["text"] as? String { FileHandle.standardError.write("[web] \(text)\n".data(using: .utf8)!) }
        case "ready":
            lastRoom = ""
            place()
        case "state":
            if let json = body["json"] as? String { UserDefaults.standard.set(json, forKey: stateKey) }
        case "secret":
            Keychain.write(body["value"] as? String)
        case "hits":
            let list = body["list"] as? [[String: Any]] ?? []
            hits = list.compactMap { item in
                guard let x = item["x"] as? Double, let y = item["y"] as? Double,
                      let w = item["w"] as? Double, let h = item["h"] as? Double else { return nil }
                return CGRect(x: x, y: y, width: w, height: h)
            }
            debugLog("누를 자리 \(hits.count)개")
            checkPointer()
        case "capture":
            capturing = body["on"] as? Bool ?? false
            checkPointer()
        case "keyboard":
            setKeyboard(body["on"] as? Bool ?? false)
        case "menu":
            menuState = body["menu"] as? [String: Any] ?? [:]
            refreshStatusTitle()
        case "copy":
            if let text = body["text"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        default: break
        }
    }
}

// MARK: - 시작

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory) // Dock 아이콘이 없다. 조작 창구는 메뉴바와 화면 위의 것들뿐
app.run()
