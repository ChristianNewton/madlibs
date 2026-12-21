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
import ScreenCaptureKit
import Accelerate
import CoreMedia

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

// MARK: - NDI sender
//
// Each new frame is sent the moment it arrives, so motion stays smooth. When
// the page isn't changing, no new frames come, so the last one is repeated to
// keep the feed at a steady rate.

final class Sender {
  private let lock = NSLock()
  private let buf = UnsafeMutableRawPointer.allocate(byteCount: outW * outH * 4, alignment: 64)
  private var have = false
  private var alpha = false
  private var lastSend: UInt64 = 0
  private(set) var error: String?
  private(set) var newFrames = 0

  init() {
    if let e = ndi_start(ndiName) { error = String(cString: e); return }
    let t = Thread { [weak self] in self?.repeatLoop() }
    t.qualityOfService = .userInteractive
    t.start()
  }

  // Copies a BGRA frame in and sends it right away. With `straightAlpha`, the
  // frame's premultiplied alpha is converted to the straight alpha NDI expects.
  func push(_ src: UnsafeRawPointer, width: Int, height: Int, stride: Int, straightAlpha: Bool) {
    guard error == nil else { return }
    lock.lock(); defer { lock.unlock() }
    let w = min(width, outW), h = min(height, outH)
    if w != outW || h != outH { memset(buf, 0, outW * outH * 4) }
    if straightAlpha {
      var s = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src), height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: stride)
      var d = vImage_Buffer(data: buf, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: outW * 4)
      // Alpha is last in BGRA just as in RGBA, so the RGBA routine does the job.
      vImageUnpremultiplyData_RGBA8888(&s, &d, vImage_Flags(kvImageNoFlags))
    } else if stride == outW * 4 && w == outW {
      memcpy(buf, src, outW * 4 * h)
    } else {
      for y in 0..<h { memcpy(buf + y * outW * 4, src + y * stride, w * 4) }
    }
    have = true
    alpha = straightAlpha
    newFrames += 1
    sendLocked()
  }

  private func sendLocked() {
    ndi_send_bgra(buf.assumingMemoryBound(to: UInt8.self), Int32(outW), Int32(outH), Int32(outW * 4), Int32(outFPS), alpha)
    lastSend = DispatchTime.now().uptimeNanoseconds
  }

  private func repeatLoop() {
    let period = 1_000_000_000 / UInt64(outFPS)
    while true {
      usleep(useconds_t(period / 4000))
      lock.lock()
      if have && DispatchTime.now().uptimeNanoseconds - lastSend >= period { sendLocked() }
      lock.unlock()
    }
  }
}

// MARK: - Capture: ScreenCaptureKit gets every frame the page draws, as it draws it

final class WindowCapture: NSObject, SCStreamOutput, SCStreamDelegate {
  private var stream: SCStream?
  private let queue = DispatchQueue(label: "madlibs.capture", qos: .userInteractive)
  var onFrame: (CVPixelBuffer) -> Void = { _ in }
  var onFail: (String) -> Void = { _ in }

  func start(windowID: CGWindowID) {
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, err in
      guard let win = content?.windows.first(where: { $0.windowID == windowID }) else {
        self.onFail(err?.localizedDescription ?? "Couldn't find the output window to capture."); return
      }
      let cfg = SCStreamConfiguration()
      cfg.width = outW; cfg.height = outH
      cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(outFPS))
      cfg.pixelFormat = kCVPixelFormatType_32BGRA
      cfg.colorSpaceName = CGColorSpace.sRGB
      cfg.showsCursor = false
      cfg.queueDepth = 4
      if #available(macOS 14.0, *) {
        cfg.ignoreShadowsSingleWindow = true
        cfg.shouldBeOpaque = false
        cfg.captureResolution = .best
      }
      let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: win), configuration: cfg, delegate: self)
      do { try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue) }
      catch { self.onFail(error.localizedDescription); return }
      s.startCapture { e in if let e { self.onFail(e.localizedDescription) } }
      self.stream = s
    }
  }

  func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen,
          let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
          let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
          let pb = sb.imageBuffer else { return }
    onFrame(pb)
  }
  func stream(_ s: SCStream, didStopWithError e: Error) { onFail(e.localizedDescription) }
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
  // The preview: every frame sent over NDI, shown the moment it's sent (transitions too).
  let preview = NSView()
  let previewLayer = CALayer()
  var status = NSTextField(labelWithString: "Starting…")
  var keyBox: NSButton!
  var sender: Sender!
  let capturer = WindowCapture()
  var smooth = false              // true once ScreenCaptureKit is delivering frames
  var captureNote = ""            // why it isn't, if it isn't
  var snapping = false, lastNew = 0
  // Read from the capture thread too; a plain Bool is fine for an on/off switch.
  var keyed = defaults.bool(forKey: "keyed")
  var popups: [NSWindow] = []
  let proxy = SiteProxy()
  let room = defaults.string(forKey: "room").map { "?room=" + $0 } ?? ""
  let debug = ProcessInfo.processInfo.environment["MADLIBS_DEBUG"] != nil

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

  // For the output page: no tip or cursor, and the background removed when keying.
  func outputScripts(_ c: WKUserContentController) {
    c.removeAllUserScripts()
    c.addUserScript(WKUserScript(
      source: "window.PUBLIC_ORIGIN = \(String(reflecting: site.absoluteString)); window.MADLIBS_APP = true;",
      injectionTime: .atDocumentStart, forMainFrameOnly: true))
    c.addUserScript(WKUserScript(source: """
      window.__madlibsKey = (on) => document.documentElement.classList.toggle('key', on);
      __madlibsKey(\(keyed));
      addEventListener('DOMContentLoaded', () => {
        const s = document.createElement('style');
        s.textContent = '#hint{display:none!important} body{cursor:none}' +
          ' html.key, html.key body { background: transparent !important }' +
          ' html.key .stage { background: none !important }';
        document.head.appendChild(s);
      });
      """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
  }

  func applicationDidFinishLaunching(_ n: Notification) {
    buildMenu()
    sender = Sender()

    // The output page, never shown: it's what goes out over NDI.
    outputWindow = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: outW, height: outH),
                            styleMask: .borderless, backing: .buffered, defer: false)
    outputWindow.isReleasedWhenClosed = false
    outputWindow.isOpaque = false
    outputWindow.backgroundColor = .clear
    outputWindow.hasShadow = false
    let oc = config()
    outputScripts(oc.userContentController)
    // The hidden page must keep running and drawing as if it were on screen.
    for key in ["_hiddenPageDOMTimerThrottlingEnabled", "_hiddenPageDOMTimerThrottlingAutoIncreases",
                "_pageVisibilityBasedProcessSuppressionEnabled"] {
      setPrivate(oc.preferences, key, false)
    }
    // Size the page so it draws exactly 1920x1080 pixels on this Mac's screen (2x on Retina),
    // with the page itself still laid out at 1920x1080. Then no frame needs scaling.
    let scale = outputWindow.backingScaleFactor
    let size = NSSize(width: CGFloat(outW) / scale, height: CGFloat(outH) / scale)
    outputWindow.setContentSize(size)
    outputView = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: oc)
    outputView.pageZoom = 1 / scale
    setPrivate(outputView, "_windowOcclusionDetectionEnabled", false)
    setPrivate(outputView, "_drawsBackground", false)   // so keying can be see-through
    outputWindow.contentView = outputView
    outputWindow.orderFront(nil)
    outputView.load(URLRequest(url: URL(string: "\(appOrigin)/screen\(room)")!))

    // The operator page, with the NDI preview and status along the bottom.
    operatorView = WKWebView(frame: .zero, configuration: config())
    operatorView.uiDelegate = self
    operatorView.load(URLRequest(url: URL(string: "\(appOrigin)/operator\(room)")!))

    preview.wantsLayer = true
    preview.layer?.backgroundColor = NSColor(patternImage: Self.checkerboard()).cgColor
    preview.layer?.addSublayer(previewLayer)
    previewLayer.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
    previewLayer.contentsGravity = .resizeAspect
    previewLayer.actions = ["contents": NSNull()]   // no fade between frames: show each as it is
    preview.toolTip = "Exactly what is being sent over NDI"
    status.font = .systemFont(ofSize: 13)
    status.textColor = .secondaryLabelColor
    status.lineBreakMode = .byWordWrapping
    status.maximumNumberOfLines = 4
    status.preferredMaxLayoutWidth = 700
    let title = NSTextField(labelWithString: "NDI output")
    title.font = .boldSystemFont(ofSize: 13)
    keyBox = NSButton(checkboxWithTitle: "Transparent background, for keying the lyrics over something else",
                      target: self, action: #selector(toggleKey))
    keyBox.state = keyed ? .on : .off
    let text = NSStackView(views: [title, status, keyBox])
    text.orientation = .vertical; text.alignment = .leading; text.spacing = 5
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
      preview.widthAnchor.constraint(equalToConstant: 320),
      preview.heightAnchor.constraint(equalToConstant: 180),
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

    startCapture()
    // Fallback capture, used only until (or unless) ScreenCaptureKit runs.
    let tick = Timer(timeInterval: 1.0 / Double(outFPS), repeats: true) { [weak self] _ in self?.snapshot() }
    RunLoop.main.add(tick, forMode: .common)
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.drawStatus() }
    drawStatus()
    if let js = ProcessInfo.processInfo.environment["MADLIBS_DEBUG_JS"] {
      DispatchQueue.main.asyncAfter(deadline: .now() + 6) { self.operatorView.evaluateJavaScript(js) }
    }
  }

  func startCapture() {
    guard sender.error == nil else { return }
    if !CGPreflightScreenCaptureAccess() {
      CGRequestScreenCaptureAccess()   // asks once; macOS remembers the answer
      captureNote = "For the smoothest output, allow Mad Libs NDI in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen it."
      return
    }
    capturer.onFrame = { [weak self] pb in
      guard let self else { return }
      CVPixelBufferLockBaseAddress(pb, .readOnly)
      if let base = CVPixelBufferGetBaseAddress(pb) {
        self.sender.push(base, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb),
                         stride: CVPixelBufferGetBytesPerRow(pb), straightAlpha: self.keyed)
      }
      CVPixelBufferUnlockBaseAddress(pb, .readOnly)
      // The frame just sent, shown straight from the capture's own memory (no copy).
      if let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() {
        DispatchQueue.main.async { self.previewLayer.contents = surface }
      }
      if !self.smooth { DispatchQueue.main.async { self.smooth = true; self.captureNote = "" } }
    }
    capturer.onFail = { [weak self] msg in
      DispatchQueue.main.async { self?.smooth = false; self?.captureNote = "Smooth capture stopped (\(msg)), using the fallback." }
    }
    capturer.start(windowID: CGWindowID(outputWindow.windowNumber))
  }

  // Fallback: grab still pictures of the page. Not as smooth.
  func snapshot() {
    guard !smooth, sender.error == nil, !snapping, !outputView.isLoading else { return }
    snapping = true
    let cfg = WKSnapshotConfiguration()
    cfg.rect = outputView.bounds
    cfg.snapshotWidth = NSNumber(value: Double(outputView.bounds.width))
    cfg.afterScreenUpdates = false
    let straight = keyed
    outputView.takeSnapshot(with: cfg) { [weak self] img, _ in
      guard let self else { return }
      guard let img, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { self.snapping = false; return }
      DispatchQueue.global(qos: .userInteractive).async {
        var data = Data(count: outW * outH * 4)
        data.withUnsafeMutableBytes { p in
          let ctx = CGContext(data: p.baseAddress, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: outW * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
          ctx.interpolationQuality = cg.width == outW ? .none : .high
          ctx.draw(cg, in: CGRect(x: 0, y: 0, width: outW, height: outH))
          self.sender.push(p.baseAddress!, width: outW, height: outH, stride: outW * 4, straightAlpha: straight)
        }
        let shown = CGImage(width: outW, height: outH, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: outW * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                            provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        DispatchQueue.main.async { self.previewLayer.contents = shown }
        DispatchQueue.main.async { self.snapping = false }
      }
    }
  }

  @objc func toggleKey() {
    keyed = keyBox.state == .on
    defaults.set(keyed, forKey: "keyed")
    outputScripts(outputView.configuration.userContentController)   // keeps it after a page reload
    outputView.evaluateJavaScript("__madlibsKey(\(keyed))")
    drawStatus()
  }

  static func checkerboard() -> NSImage {
    NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in
      NSColor(white: 0.18, alpha: 1).setFill(); r.fill()
      NSColor(white: 0.28, alpha: 1).setFill()
      NSRect(x: 0, y: 0, width: 6, height: 6).fill(); NSRect(x: 6, y: 6, width: 6, height: 6).fill()
      return true
    }
  }

  func drawStatus() {
    if let e = sender.error { status.stringValue = e; status.textColor = .systemRed; return }
    let rate = sender.newFrames - lastNew; lastNew = sender.newFrames
    if debug {
      outputView.evaluateJavaScript("JSON.stringify([innerWidth, Sync.local.index, document.documentElement.className])") { r, _ in
        print("smooth=\(self.smooth) new frames \(rate)/s keyed=\(self.keyed) page \(r ?? "?") \(self.captureNote)"); fflush(stdout)
      }
    }
    let n = ndi_connections()
    let who = n == 0 ? "Nothing is receiving it yet." : n == 1 ? "1 receiver connected." : "\(n) receivers connected."
    let how = smooth ? "Smooth capture" : "Basic capture"
    let bg = keyed ? " Transparent background (with alpha)." : ""
    status.textColor = !captureNote.isEmpty ? .systemOrange : n > 0 ? .systemGreen : .secondaryLabelColor
    status.stringValue = "Sending \"\(Host.current().localizedName ?? "This Mac") (\(ndiName))\" at \(outW)×\(outH), \(outFPS) fps. \(how), \(rate) new frames in the last second.\(bg) \(who)"
      + (captureNote.isEmpty ? "\nIn ProPresenter, add it as a Live Video input." : "\n" + captureNote)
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
