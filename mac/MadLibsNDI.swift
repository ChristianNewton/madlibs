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
// Frames go out on one steady clock: exactly 60 a second, paced by NDI itself.
// Before each one, `beforeFrame` runs (the app draws the next step of a fade
// there), so every step of a fade lands on its own frame.

final class Sender {
  private let lock = NSLock()
  private let buf = UnsafeMutableRawPointer.allocate(byteCount: outW * outH * 4, alignment: 64)
  private var have = false
  private var alpha = false
  private(set) var error: String?
  private(set) var newFrames = 0
  private(set) var sent = 0
  var beforeFrame: () -> Void = {}

  init() {
    if let e = ndi_start(ndiName) { error = String(cString: e); return }
    let t = Thread { [weak self] in self?.loop() }
    t.qualityOfService = .userInteractive
    t.start()
  }

  // Copies in the frame to send next. With `straightAlpha`, the frame's
  // premultiplied alpha is converted to the straight alpha NDI expects.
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
  }

  private func loop() {
    while true {
      beforeFrame()
      lock.lock()
      if have {
        // Waits until this frame's turn, so frames leave exactly 1/60 s apart.
        ndi_send_bgra(buf.assumingMemoryBound(to: UInt8.self), Int32(outW), Int32(outH), Int32(outW * 4), Int32(outFPS), alpha)
        sent += 1
      }
      lock.unlock()
      if !have { usleep(16_000) }
    }
  }
}

// MARK: - Output: each slide is a still picture; the app draws the fades

// The page is only drawn when a slide changes. The app takes an exact picture
// of it, then blends from the old picture to the new one itself, 60 times a
// second, like the page's own 0.35 s fade. That keeps every fade perfectly smooth,
// whatever the Mac is doing, and needs no Screen Recording permission.

final class Compositor {
  private let q = DispatchQueue(label: "madlibs.compose", qos: .userInteractive)
  private let sender: Sender
  private var pool: CVPixelBufferPool?
  private var current: CVPixelBuffer?            // what's on air now
  private var from: CVPixelBuffer?, to: CVPixelBuffer?
  private var fadeStart: UInt64 = 0
  private var fading = false
  private let fadeSeconds = 0.35                  // same as the page (.slide transition)
  var straightAlpha: () -> Bool = { false }
  var onShow: (IOSurface) -> Void = { _ in }

  init(sender: Sender) {
    self.sender = sender
    let attrs: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey: outW, kCVPixelBufferHeightKey: outH,
      kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
      kCVPixelBufferBytesPerRowAlignmentKey: 64,
    ]
    CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
    sender.beforeFrame = { [weak self] in self?.q.sync { self?.tick() } }
  }

  // A new picture of the page. With fade, blend to it; otherwise cut to it
  // (during a fade, it just becomes what the fade is heading to).
  func show(_ image: CGImage, fade: Bool) {
    q.async {
      guard let pb = self.newBuffer() else { return }
      CVPixelBufferLockBaseAddress(pb, [])
      if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: outW, height: outH, bitsPerComponent: 8,
                             bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
        ctx.clear(CGRect(x: 0, y: 0, width: outW, height: outH))
        ctx.interpolationQuality = image.width == outW ? .none : .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: outW, height: outH))
      }
      CVPixelBufferUnlockBaseAddress(pb, [])
      if fade, let cur = self.current {
        self.from = cur; self.to = pb
        self.fadeStart = DispatchTime.now().uptimeNanoseconds
        self.fading = true
      } else if self.fading {
        self.to = pb
      } else {
        self.current = pb
        self.output(pb)
      }
    }
  }

  // Send the picture again, e.g. after the transparent background is switched.
  func resend() { q.async { if let c = self.current, !self.fading { self.output(c) } } }

  private func tick() {
    guard fading, let a = from, let b = to else { return }
    let t = Double(DispatchTime.now().uptimeNanoseconds - fadeStart) / 1e9 / fadeSeconds
    if t >= 1 {
      fading = false; from = nil; to = nil
      current = b
      output(b)
      return
    }
    guard let out = newBuffer() else { return }
    blend(a, b, out, Self.ease(t))
    current = out
    output(out)
  }

  // CSS "ease": cubic-bezier(0.25, 0.1, 0.25, 1).
  static func ease(_ x: Double) -> Double {
    func bez(_ t: Double, _ p1: Double, _ p2: Double) -> Double { 3 * (1 - t) * (1 - t) * t * p1 + 3 * (1 - t) * t * t * p2 + t * t * t }
    var lo = 0.0, hi = 1.0
    for _ in 0..<20 { let m = (lo + hi) / 2; if bez(m, 0.25, 0.25) < x { lo = m } else { hi = m } }
    return bez((lo + hi) / 2, 0.1, 1)
  }

  // out = a + (b - a) * t, on every byte (premultiplied, so alpha fades right too).
  private func blend(_ a: CVPixelBuffer, _ b: CVPixelBuffer, _ out: CVPixelBuffer, _ t: Double) {
    for pb in [a, b] { CVPixelBufferLockBaseAddress(pb, .readOnly) }
    CVPixelBufferLockBaseAddress(out, [])
    let pa = UnsafeRawPointer(CVPixelBufferGetBaseAddress(a)!), pbb = UnsafeRawPointer(CVPixelBufferGetBaseAddress(b)!)
    let po = CVPixelBufferGetBaseAddress(out)!
    let total = CVPixelBufferGetBytesPerRow(out) * outH
    let w = UInt16(max(0, min(256, Int((t * 256).rounded()))))
    let vw = SIMD32<UInt16>(repeating: w), viw = SIMD32<UInt16>(repeating: 256 - w)
    let parts = 8, chunk = (total / parts) & ~31
    DispatchQueue.concurrentPerform(iterations: parts) { p in
      var i = p * chunk
      let end = p == parts - 1 ? total : i + chunk
      while i + 32 <= end {
        let x = SIMD32<UInt16>(truncatingIfNeeded: pa.loadUnaligned(fromByteOffset: i, as: SIMD32<UInt8>.self))
        let y = SIMD32<UInt16>(truncatingIfNeeded: pbb.loadUnaligned(fromByteOffset: i, as: SIMD32<UInt8>.self))
        po.storeBytes(of: SIMD32<UInt8>(truncatingIfNeeded: (x &* viw &+ y &* vw) &>> 8), toByteOffset: i, as: SIMD32<UInt8>.self)
        i += 32
      }
    }
    CVPixelBufferUnlockBaseAddress(out, [])
    for pb in [a, b] { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
  }

  private func newBuffer() -> CVPixelBuffer? {
    var pb: CVPixelBuffer?
    guard let pool else { return nil }
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
    return pb
  }

  private func output(_ pb: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    if let base = CVPixelBufferGetBaseAddress(pb) {
      sender.push(base, width: outW, height: outH, stride: CVPixelBufferGetBytesPerRow(pb), straightAlpha: straightAlpha())
    }
    CVPixelBufferUnlockBaseAddress(pb, .readOnly)
    if let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() {
      DispatchQueue.main.async { self.onShow(surface) }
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

final class App: NSObject, NSApplicationDelegate, WKUIDelegate, NSWindowDelegate, WKScriptMessageHandler {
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
  var compositor: Compositor!
  var snapSeq = 0, shownSeq = 0, lastNew = 0, fades = 0
  var serverNote = ""            // how often the pages are asking the server (from the page)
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
      // The app draws the fades, so the page switches slides instantly and
      // says when it has: fade for a new slide, cut for anything else.
      let fade = false, queued = false;
      const tell = (f) => {
        fade = fade || f;
        if (queued) return;
        queued = true;
        requestAnimationFrame(() => requestAnimationFrame(() => {
          queued = false;
          window.webkit.messageHandlers.madlibs.postMessage({ fade });
          fade = false;
        }));
      };
      addEventListener('DOMContentLoaded', () => {
        const s = document.createElement('style');
        s.textContent = '#hint{display:none!important} body{cursor:none} .slide{transition:none!important}' +
          ' html.key, html.key body { background: transparent !important }' +
          ' html.key .stage { background: none !important }';
        document.head.appendChild(s);
        new MutationObserver((ms) => tell(ms.some((m) => m.type === 'attributes' && m.attributeName === 'style' &&
          m.target.classList && m.target.classList.contains('slide'))))
          .observe(document.documentElement, { subtree: true, childList: true, characterData: true, attributes: true });
        tell(false);
      });
      addEventListener('load', () => tell(false));
      if (document.fonts) document.fonts.ready.then(() => tell(false));
      """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
  }

  func applicationDidFinishLaunching(_ n: Notification) {
    buildMenu()
    sender = Sender()
    compositor = Compositor(sender: sender)
    compositor.straightAlpha = { [weak self] in self?.keyed ?? false }
    compositor.onShow = { [weak self] surface in self?.previewLayer.contents = surface }

    // The output page, never shown: it's what goes out over NDI.
    outputWindow = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: outW, height: outH),
                            styleMask: .borderless, backing: .buffered, defer: false)
    outputWindow.isReleasedWhenClosed = false
    outputWindow.isOpaque = false
    outputWindow.backgroundColor = .clear
    outputWindow.hasShadow = false
    let oc = config()
    outputScripts(oc.userContentController)
    oc.userContentController.add(self, name: "madlibs")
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
    previewLayer.frame = CGRect(x: 0, y: 0, width: 160, height: 90)
    previewLayer.contentsGravity = .resizeAspect
    previewLayer.actions = ["contents": NSNull()]   // no fade between frames: show each as it is
    preview.toolTip = "Exactly what is being sent over NDI"
    status.font = .systemFont(ofSize: 11)
    status.textColor = .secondaryLabelColor
    status.lineBreakMode = .byTruncatingTail
    status.maximumNumberOfLines = 2
    status.cell?.truncatesLastVisibleLine = true
    status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    status.toolTip = "In ProPresenter or Resolume, add it as an NDI / Live Video input."
    keyBox = NSButton(checkboxWithTitle: "Transparent background (for keying)",
                      target: self, action: #selector(toggleKey))
    keyBox.controlSize = .small
    keyBox.font = .systemFont(ofSize: 11)
    keyBox.toolTip = "Sends the lyrics with a see-through background, to key them over something else."
    keyBox.state = keyed ? .on : .off
    let text = NSStackView(views: [status, keyBox])
    text.orientation = .vertical; text.alignment = .leading; text.spacing = 3
    let bar = NSStackView(views: [preview, text])
    bar.orientation = .horizontal; bar.alignment = .centerY; bar.spacing = 10
    bar.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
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
      preview.widthAnchor.constraint(equalToConstant: 160),
      preview.heightAnchor.constraint(equalToConstant: 90),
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

    // Now and then, a fresh picture anyway, in case a change was missed.
    Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.snapshot(fade: false) }
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.drawStatus() }
    drawStatus()
    if let js = ProcessInfo.processInfo.environment["MADLIBS_DEBUG_JS"] {
      DispatchQueue.main.asyncAfter(deadline: .now() + 6) { self.operatorView.evaluateJavaScript(js) }
    }
  }

  // The output page says a slide changed: take its picture.
  func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
    let fade = ((m.body as? [String: Any])?["fade"] as? Bool) ?? false
    if fade { fades += 1 }
    snapshot(fade: fade)
    // A second look a moment later, in case the first was taken a frame early.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.snapshot(fade: false) }
  }

  func snapshot(fade: Bool) {
    guard sender.error == nil, !outputView.isLoading else { return }
    snapSeq += 1
    let seq = snapSeq
    let cfg = WKSnapshotConfiguration()
    cfg.rect = outputView.bounds
    cfg.snapshotWidth = NSNumber(value: Double(outputView.bounds.width))
    cfg.afterScreenUpdates = false
    outputView.takeSnapshot(with: cfg) { [weak self] img, _ in
      guard let self, seq > self.shownSeq || fade,
            let cg = img?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
      self.shownSeq = max(self.shownSeq, seq)
      self.compositor.show(cg, fade: fade)
    }
  }

  @objc func toggleKey() {
    keyed = keyBox.state == .on
    defaults.set(keyed, forKey: "keyed")
    outputScripts(outputView.configuration.userContentController)   // keeps it after a page reload
    outputView.evaluateJavaScript("__madlibsKey(\(keyed))")
    compositor.resend()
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
        print("new frames \(rate)/s fades \(self.fades) keyed=\(self.keyed) page \(r ?? "?") | \(self.serverNote)"); fflush(stdout)
      }
    }
    let n = ndi_connections()
    let who = n == 0 ? "nothing receiving yet" : n == 1 ? "1 receiver" : "\(n) receivers"
    let bg = keyed ? " · transparent" : ""
    status.textColor = n > 0 ? .systemGreen : .secondaryLabelColor
    status.stringValue = "NDI \"\(Host.current().localizedName ?? "This Mac") (\(ndiName))\" · \(outW)×\(outH) \(outFPS) fps\(bg) · \(who)"
      + (serverNote.isEmpty ? "" : "\n" + serverNote)
    // The app's two pages share one connection; ask whichever one is doing the asking.
    let js = "window.Sync && Sync.syncInfo ? JSON.stringify(Sync.syncInfo()) : ''"
    operatorView.evaluateJavaScript(js) { a, _ in
      self.outputView.evaluateJavaScript(js) { b, _ in
        let infos = [a, b].compactMap { ($0 as? String)?.data(using: .utf8) }
          .compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        guard let i = infos.first(where: { ($0["mode"] as? String) != "shared" }) ?? infos.first else { self.serverNote = ""; return }
        let text = (i["text"] as? String) ?? ""
        let n = (i["checksLastHour"] as? Int) ?? 0
        self.serverNote = "Server: \(text) · \(n) checks in the last hour"
      }
    }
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
