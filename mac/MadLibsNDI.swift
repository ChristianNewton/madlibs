// Mad Libs NDI: the singing computer as a Mac app.
//
// The main window is the operator page. Behind it, a hidden 1920x1080 copy of
// the output page (/screen) is captured and sent out over NDI, so no second
// display, browser window or Scan Converter is needed.
//
// Pages are served through the madlibs:// scheme: each request goes to the live
// site first, and if the internet is down, the last copy that loaded (or the
// copy built into the app) is used. So the app opens and runs with no internet.

import AppKit
import WebKit

let defaults = UserDefaults.standard
let site = URL(string: defaults.string(forKey: "site") ?? "https://madlibs.christiannewton.com")!
let ndiName = defaults.string(forKey: "ndiName") ?? "Mad Libs Lyrics"
let outW = 1920, outH = 1080, outFPS = 60
let appOrigin = "madlibs://app"

// MARK: - Pages: live site first, saved copy when offline

final class SiteProxy: NSObject, WKURLSchemeHandler {
  private var running = Set<ObjectIdentifier>()
  private let bundled = Bundle.main.resourceURL!.appendingPathComponent("site")
  private let saved: URL = {
    let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Mad Libs NDI/site")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
    let id = ObjectIdentifier(task)
    running.insert(id)
    let req = task.request
    guard let url = req.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      task.didFailWithError(URLError(.badURL)); running.remove(id); return
    }
    let path = parts.path.isEmpty ? "/" : parts.path
    let isApi = path.hasPrefix("/api/")
    let method = req.httpMethod ?? "GET"

    var target = URLComponents(url: site, resolvingAgainstBaseURL: false)!
    target.path = path
    target.percentEncodedQuery = parts.percentEncodedQuery
    var out = URLRequest(url: target.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: isApi ? 6 : 5)
    out.httpMethod = method
    out.httpBody = req.httpBody ?? Self.read(req.httpBodyStream)
    for (k, v) in req.allHTTPHeaderFields ?? [:] {
      let l = k.lowercased()
      if l == "content-type" || l.hasPrefix("x-") { out.setValue(v, forHTTPHeaderField: k) }
    }

    URLSession.shared.dataTask(with: out) { data, resp, err in
      DispatchQueue.main.async {
        guard self.running.contains(id) else { return }
        self.running.remove(id)
        if let data, let http = resp as? HTTPURLResponse {
          if !isApi && method == "GET" && http.statusCode == 200 { self.save(path, data) }
          self.reply(task, url, http.statusCode, http.mimeType ?? Self.mime(path), data)
        } else if !isApi, method == "GET", let data = self.offlineCopy(path) {
          self.reply(task, url, 200, Self.mime(path), data)
        } else {
          task.didFailWithError(err ?? URLError(.notConnectedToInternet))
        }
      }
    }.resume()
  }

  func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { running.remove(ObjectIdentifier(task)) }

  private func reply(_ task: WKURLSchemeTask, _ url: URL, _ status: Int, _ mime: String, _ data: Data) {
    let type = mime.hasPrefix("text/") || mime.contains("javascript") || mime.contains("json") ? "\(mime); charset=utf-8" : mime
    let r = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                            headerFields: ["Content-Type": type, "Cache-Control": "no-store"])!
    task.didReceive(r); task.didReceive(data); task.didFinish()
  }

  private static func fileName(_ path: String) -> String {
    var p = String(path.drop(while: { $0 == "/" }))
    if p.isEmpty { p = "index" }
    if !p.contains(".") { p += ".html" }
    return p.replacingOccurrences(of: "..", with: "")
  }
  private func save(_ path: String, _ data: Data) {
    let f = saved.appendingPathComponent(Self.fileName(path))
    try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: f, options: .atomic)
  }
  private func offlineCopy(_ path: String) -> Data? {
    let name = Self.fileName(path)
    return (try? Data(contentsOf: saved.appendingPathComponent(name))) ?? (try? Data(contentsOf: bundled.appendingPathComponent(name)))
  }
  private static func mime(_ path: String) -> String {
    switch (fileName(path) as NSString).pathExtension.lowercased() {
    case "html": return "text/html"
    case "js": return "text/javascript"
    case "css": return "text/css"
    case "json", "webmanifest": return "application/json"
    case "png": return "image/png"
    case "jpg", "jpeg": return "image/jpeg"
    case "svg": return "image/svg+xml"
    default: return "application/octet-stream"
    }
  }
  private static func read(_ stream: InputStream?) -> Data? {
    guard let s = stream else { return nil }
    s.open(); defer { s.close() }
    var d = Data(); var buf = [UInt8](repeating: 0, count: 16384)
    while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; d.append(buf, count: n) }
    return d
  }
}

// MARK: - NDI sender: repeats the newest frame at a steady 60 fps

final class Sender {
  private let lock = NSLock()
  private var frame: Data?
  private(set) var error: String?

  init() {
    if let e = ndi_start(ndiName) { error = String(cString: e); return }
    let t = Thread { [weak self] in self?.loop() }
    t.qualityOfService = .userInteractive
    t.start()
  }
  func put(_ d: Data) { lock.lock(); frame = d; lock.unlock() }
  private func loop() {
    while true {
      lock.lock(); let d = frame; lock.unlock()
      guard let d else { Thread.sleep(forTimeInterval: 0.05); continue }
      d.withUnsafeBytes { p in ndi_send_bgra(p.bindMemory(to: UInt8.self).baseAddress, Int32(outW), Int32(outH), Int32(outW * 4), Int32(outFPS)) }
    }
  }
}

// Turns off a WebKit setting that has no public switch, if this macOS has it.
func setPrivate(_ obj: NSObject, _ key: String, _ value: Bool) {
  // Key-value coding finds the private "_setX:" setter when given the key "x".
  let name = String(key.dropFirst())
  let setter = "_set" + name.prefix(1).uppercased() + name.dropFirst() + ":"
  if obj.responds(to: Selector(setter)) { obj.setValue(value, forKey: name) }
  else { NSLog("Mad Libs NDI: no \(setter)") }
}

// MARK: - App

final class App: NSObject, NSApplicationDelegate, WKUIDelegate, NSWindowDelegate {
  var main: NSWindow!
  var operatorView: WKWebView!
  var outputWindow: NSWindow!
  var outputView: WKWebView!
  var preview = NSImageView()
  var status = NSTextField(labelWithString: "Starting…")
  var sender: Sender!
  var snapping = false, frames = 0, lastFrames = 0, lastSize = ""
  var popups: [NSWindow] = []
  let proxy = SiteProxy()
  let room = defaults.string(forKey: "room").map { "?room=" + $0 } ?? ""

  func config() -> WKWebViewConfiguration {
    let c = WKWebViewConfiguration()
    c.setURLSchemeHandler(proxy, forURLScheme: "madlibs")
    c.websiteDataStore = .default()
    c.preferences.javaScriptCanOpenWindowsAutomatically = true
    c.userContentController.addUserScript(WKUserScript(
      source: "window.PUBLIC_ORIGIN = \(String(reflecting: site.absoluteString)); window.MADLIBS_APP = true;",
      injectionTime: .atDocumentStart, forMainFrameOnly: true))
    return c
  }

  func applicationDidFinishLaunching(_ n: Notification) {
    buildMenu()
    sender = Sender()

    // The output page, never shown: it's what goes out over NDI.
    outputWindow = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: outW, height: outH),
                            styleMask: .borderless, backing: .buffered, defer: false)
    outputWindow.isReleasedWhenClosed = false
    let oc = config()
    // The hidden page must keep running and drawing as if it were on screen.
    for key in ["_hiddenPageDOMTimerThrottlingEnabled", "_hiddenPageDOMTimerThrottlingAutoIncreases",
                "_pageVisibilityBasedProcessSuppressionEnabled"] {
      setPrivate(oc.preferences, key, false)
    }
    oc.userContentController.addUserScript(WKUserScript(
      source: "addEventListener('DOMContentLoaded', () => { const s = document.createElement('style'); s.textContent = '#hint{display:none!important} body{cursor:none}'; document.head.appendChild(s); });",
      injectionTime: .atDocumentStart, forMainFrameOnly: true))
    // Size the page so it draws exactly 1920x1080 pixels on this Mac's screen (2x on Retina),
    // with the page itself still laid out at 1920x1080. Then no frame needs scaling.
    let scale = outputWindow.backingScaleFactor
    let size = NSSize(width: CGFloat(outW) / scale, height: CGFloat(outH) / scale)
    outputWindow.setContentSize(size)
    outputView = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: oc)
    outputView.pageZoom = 1 / scale
    setPrivate(outputView, "_windowOcclusionDetectionEnabled", false)
    outputWindow.contentView = outputView
    outputWindow.orderFront(nil)
    outputView.load(URLRequest(url: URL(string: "\(appOrigin)/screen\(room)")!))

    // The operator page, with the NDI preview and status along the bottom.
    operatorView = WKWebView(frame: .zero, configuration: config())
    operatorView.uiDelegate = self
    operatorView.load(URLRequest(url: URL(string: "\(appOrigin)/operator\(room)")!))

    preview.imageScaling = .scaleProportionallyUpOrDown
    preview.wantsLayer = true
    preview.layer?.backgroundColor = NSColor.black.cgColor
    status.font = .systemFont(ofSize: 13)
    status.textColor = .secondaryLabelColor
    status.lineBreakMode = .byWordWrapping
    status.maximumNumberOfLines = 3
    let title = NSTextField(labelWithString: "NDI output")
    title.font = .boldSystemFont(ofSize: 13)
    let text = NSStackView(views: [title, status])
    text.orientation = .vertical; text.alignment = .leading; text.spacing = 4
    let bar = NSStackView(views: [preview, text])
    bar.orientation = .horizontal; bar.alignment = .centerY; bar.spacing = 14
    bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
    let root = NSView()
    for v in [operatorView!, bar] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
    NSLayoutConstraint.activate([
      operatorView.topAnchor.constraint(equalTo: root.topAnchor),
      operatorView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      operatorView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      bar.topAnchor.constraint(equalTo: operatorView.bottomAnchor),
      bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      bar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      preview.widthAnchor.constraint(equalToConstant: 192),
      preview.heightAnchor.constraint(equalToConstant: 108),
    ])

    main = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 860),
                    styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    main.title = "Mad Libs"
    main.contentView = root
    main.delegate = self
    main.setFrameAutosaveName("MadLibsMain")
    if !main.setFrameUsingName("MadLibsMain") { main.center() }
    main.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)

    let tick = Timer(timeInterval: 1.0 / Double(outFPS), repeats: true) { [weak self] _ in self?.capture() }
    RunLoop.main.add(tick, forMode: .common)
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.drawStatus() }
    drawStatus()
  }

  // Grab the output page and hand it to NDI.
  func capture() {
    guard sender.error == nil, !snapping, !outputView.isLoading || frames > 0 else { return }
    snapping = true
    let cfg = WKSnapshotConfiguration()
    cfg.rect = outputView.bounds
    cfg.snapshotWidth = NSNumber(value: Double(outputView.bounds.width))
    cfg.afterScreenUpdates = false
    outputView.takeSnapshot(with: cfg) { [weak self] img, _ in
      guard let self else { return }
      guard let img, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { self.snapping = false; return }
      self.frames += 1
      let showPreview = self.frames % 4 == 0
      self.lastSize = "\(cg.width)x\(cg.height)"
      DispatchQueue.global(qos: .userInteractive).async {
        var data = Data(count: outW * outH * 4)
        data.withUnsafeMutableBytes { p in
          let ctx = CGContext(data: p.baseAddress, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: outW * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
          ctx.interpolationQuality = cg.width == outW ? .none : .high
          ctx.draw(cg, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        }
        self.sender.put(data)
        // The preview is drawn from the very pixels handed to NDI.
        let sent = showPreview ? Self.image(from: data) : nil
        DispatchQueue.main.async {
          if let sent { self.preview.image = sent }
          self.snapping = false
        }
      }
    }
  }

  static func image(from data: Data) -> NSImage? {
    guard let provider = CGDataProvider(data: data as CFData),
          let cg = CGImage(width: outW, height: outH, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: outW * 4,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: outW, height: outH))
  }

  func drawStatus() {
    if let e = sender.error { status.stringValue = e; status.textColor = .systemRed; return }
    let rate = frames - lastFrames; lastFrames = frames
    if ProcessInfo.processInfo.environment["MADLIBS_DEBUG"] != nil {
      outputView.evaluateJavaScript("JSON.stringify([innerWidth, innerHeight, Sync.local, document.body.innerText.slice(0, 80)])") { r, _ in
        print("capture \(rate)/s, frame \(self.lastSize), page \(r ?? "?")"); fflush(stdout)
      }
    }
    let n = ndi_connections()
    let who = n == 0 ? "Nothing is receiving it yet." : n == 1 ? "1 receiver connected." : "\(n) receivers connected."
    status.textColor = n > 0 ? .systemGreen : .secondaryLabelColor
    status.stringValue = "Sending \"\(Host.current().localizedName ?? "This Mac") (\(ndiName))\" at \(outW)×\(outH), \(outFPS) fps (page updating \(rate)×/s). \(who)\nIn ProPresenter, add it as a Live Video input."
  }

  // Closing the main window quits (the hidden output window doesn't count).
  func windowWillClose(_ n: Notification) {
    if (n.object as? NSWindow) === main { NSApp.terminate(nil) }
  }

  // "Open output window" on the operator page: still works, for a real HDMI screen.
  func webView(_ webView: WKWebView, createWebViewWith c: WKWebViewConfiguration,
               for action: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? {
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
                     styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    let v = WKWebView(frame: .zero, configuration: c)
    v.uiDelegate = self
    w.contentView = v
    w.title = "Mad Libs output"
    w.isReleasedWhenClosed = false
    w.collectionBehavior = .fullScreenPrimary
    w.center(); w.makeKeyAndOrderFront(nil)
    popups.append(w)
    return v
  }
  func webViewDidClose(_ webView: WKWebView) { webView.window?.close() }

  func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler done: @escaping () -> Void) {
    let a = NSAlert(); a.messageText = m; a.runModal(); done()
  }
  func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler done: @escaping (Bool) -> Void) {
    let a = NSAlert(); a.messageText = m; a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
    done(a.runModal() == .alertFirstButtonReturn)
  }
  func webView(_ w: WKWebView, runJavaScriptTextInputPanelWithPrompt p: String, defaultText t: String?, initiatedByFrame f: WKFrameInfo, completionHandler done: @escaping (String?) -> Void) {
    let a = NSAlert(); a.messageText = p; a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); field.stringValue = t ?? ""
    a.accessoryView = field
    done(a.runModal() == .alertFirstButtonReturn ? field.stringValue : nil)
  }

  @objc func reloadPages() { operatorView.reload(); outputView.reload() }

  func buildMenu() {
    let bar = NSMenu()
    func menu(_ title: String, _ items: [NSMenuItem]) {
      let top = NSMenuItem(); let m = NSMenu(title: title)
      items.forEach(m.addItem); top.submenu = m; bar.addItem(top)
    }
    func item(_ t: String, _ a: Selector?, _ k: String, _ target: AnyObject? = nil) -> NSMenuItem {
      let i = NSMenuItem(title: t, action: a, keyEquivalent: k); i.target = target; return i
    }
    menu("Mad Libs", [item("Hide Mad Libs", #selector(NSApplication.hide(_:)), "h"), .separator(),
                      item("Quit Mad Libs", #selector(NSApplication.terminate(_:)), "q")])
    menu("Edit", [item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "Z"), .separator(),
                  item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
                  item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a")])
    menu("View", [item("Reload Pages", #selector(reloadPages), "r", self)])
    menu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
    NSApp.mainMenu = bar
  }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
