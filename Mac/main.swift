// Displayit for Mac: captures a display and serves it to a phone browser on the same Wi-Fi.
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Network
import ScreenCaptureKit
import SwiftUI

setvbuf(stdout, nil, _IONBF, 0)
let port: UInt16 = 8737
let testMode = CommandLine.arguments.contains("--test")
/// Stays the same between launches, so the phone doesn't need a new scan every time.
let token: String = {
    if let saved = UserDefaults.standard.string(forKey: "token"), saved.count == 8 { return saved }
    let fresh = (0..<8).map { _ in String("abcdefghjkmnpqrstuvwxyz23456789".randomElement()!) }.joined()
    UserDefaults.standard.set(fresh, forKey: "token")
    return fresh
}()

final class FrameStore: @unchecked Sendable {
    private let lock = NSLock()
    private var jpeg = Data()
    private var seq = 0
    private var lastClient = Date.distantPast
    private var info = ""
    private var frameTimes: [Date] = []
    private(set) var frameSize = CGSize.zero
    private var meta = Meta()
    private var phone: PhoneState?
    /// Called on the main queue when the phone sends what it is showing.
    var onPhoneState: ((PhoneState) -> Void)?

    func setInfo(_ text: String) { lock.lock(); info = text; lock.unlock() }
    var infoText: String { lock.lock(); defer { lock.unlock() }; return info }
    func set(_ data: Data, size: CGSize) {
        lock.lock(); defer { lock.unlock() }
        jpeg = data; seq += 1; frameSize = size
        let now = Date()
        frameTimes.append(now)
        frameTimes.removeAll { now.timeIntervalSince($0) > 0.5 }
    }
    func get() -> (Data, Int) { lock.lock(); defer { lock.unlock() }; lastClient = Date(); return (jpeg, seq) }
    func peek() -> (Data, Int) { lock.lock(); defer { lock.unlock() }; return (jpeg, seq) }
    var phoneConnected: Bool { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(lastClient) < 3 }

    /// Playing = the picture keeps changing, or Resolve's playhead moved just now.
    var playing: Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        return frameTimes.filter { now.timeIntervalSince($0) < 0.4 }.count >= 4
            || (!meta.timecode.isEmpty && now.timeIntervalSince(resolveTimecodeAt) < 0.45)
    }
    private var resolveTimecodeAt = Date.distantPast

    /// Refreshes the details sent to the phone. Main thread.
    func updateMeta() {
        var m = Meta()
        if capture.cleanFeed != nil { m.app = "DaVinci Resolve" }
        else if let feed = capture.screenFeed { m.app = feed.app }
        else if let v = capture.viewer { m.app = v.appName }
        else { m.app = "Mac screen" }
        var tcAt = Date.distantPast
        if m.app == "DaVinci Resolve", resolveInfo.width > 0 {
            m.sequence = resolveInfo.timeline
            m.width = resolveInfo.width; m.height = resolveInfo.height
            m.fps = resolveInfo.fps
            m.timecode = resolveInfo.timecode
            tcAt = resolveInfo.timecodeAt
        } else if m.app == "After Effects", aeInfo.width > 0 {
            m.sequence = aeInfo.name
            m.width = aeInfo.width; m.height = aeInfo.height
            m.fps = aeInfo.fps
            m.timecode = aeInfo.timecode
        }
        lock.lock()
        if m.width == 0 { m.width = Int(frameSize.width); m.height = Int(frameSize.height) }
        meta = m
        resolveTimecodeAt = tcAt
        lock.unlock()
    }

    func currentMeta() -> Meta {
        let playing = self.playing
        lock.lock(); defer { lock.unlock() }
        var m = meta
        m.playing = playing
        return m
    }

    func setPhone(_ state: PhoneState) {
        lock.lock(); phone = state; lock.unlock()
        DispatchQueue.main.async { self.onPhoneState?(state) }
    }
    var phoneState: PhoneState? { lock.lock(); defer { lock.unlock() }; return phone }
}
let store = FrameStore()
let ciContext = CIContext()

/// While true, new pictures aren't sent: the phone keeps the last good one (used while the frame is being found again).
nonisolated(unsafe) var holdFrames = false

func encode(_ image: CIImage) {
    guard !holdFrames else { return }
    let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
    if let data = ciContext.jpegRepresentation(of: image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                               options: [quality: 0.8]) {
        store.set(data, size: image.extent.size)
    }
}

final class Capture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "capture")
    private(set) var current: CGDirectDisplayID = 0
    /// Set while sending part of an editor's window instead of a whole display.
    private(set) var viewer: ViewerArea?
    var onFallback: (() -> Void)?
    /// Longest side of the picture sent to the phone, in pixels (the phone's quality setting).
    private(set) var maxSide: CGFloat = 1920
    private var restart: (() async throws -> Void)?

    /// Changes the picture size and restarts whatever is being captured at the new size.
    func setMaxSide(_ side: CGFloat) async {
        let side = min(3840, max(720, side))
        guard side != maxSide else { return }
        maxSide = side
        print("Picture size: up to \(Int(side)) px")
        if let restart { try? await restart() }
    }

    func displays() async throws -> [SCDisplay] {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays
    }

    func start(_ id: CGDirectDisplayID?) async throws {
        let all = try await displays()
        // Whole screen always means a physical monitor. In automatic mode
        // wait on the dedicated output until an editor feed is identified.
        if let id, !all.contains(where: { $0.displayID == id }) {
            throw NSError(domain:"Displayit", code:3, userInfo:[NSLocalizedDescriptionKey:"That display is unavailable."])
        }
        guard let display = all.first(where: { $0.displayID == id })
                ?? all.first(where: { $0.displayID == virtualScreen?.displayID })
                ?? all.first(where: { $0.displayID != CGMainDisplayID() })
                ?? all.first else { return }
        let config = SCStreamConfiguration()
        let scale = min(1.0, Double(maxSide) / Double(max(display.width, display.height)))
        config.width = Int(Double(display.width) * scale) & ~1
        config.height = Int(Double(display.height) * scale) & ~1
        try await run(SCContentFilter(display: display, excludingWindows: []), config)
        restart = { [weak self] in try await self?.start(id) }
        current = display.displayID
        viewer = nil
        print("Capturing display \(display.displayID) (\(display.width)x\(display.height))")
    }

    /// Sends only the chosen area of an editor's window. Moving the window is fine;
    /// resizing it or changing the editor's layout means choosing the area again.
    func startViewer(_ area: ViewerArea) async throws {
        let filter: SCContentFilter
        let bounds: CGSize
        if let bundleID = area.bundleID {
            guard let window = try await editorWindow(bundleID, size: area.windowSize) else {
                throw NSError(domain: "Displayit", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(area.appName) isn't on screen"])
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            bounds = window.frame.size
        } else {
            let all = try await displays()
            guard let display = all.first(where: { $0.displayID == area.displayID }) else {
                throw NSError(domain: "Displayit", code: 1, userInfo: [NSLocalizedDescriptionKey: "That screen isn't connected"])
            }
            filter = SCContentFilter(display: display, excludingWindows: [])
            bounds = display.frame.size
        }
        let rect = area.rect.intersection(CGRect(origin: .zero, size: bounds))
        guard rect.width > 20, rect.height > 20 else {
            throw NSError(domain: "Displayit", code: 2, userInfo: [NSLocalizedDescriptionKey: "The \(area.appName) window changed size. Select the viewer again."])
        }
        let config = SCStreamConfiguration()
        config.sourceRect = rect
        config.ignoreShadowsSingleWindow = area.bundleID != nil
        let pixels = CGFloat(filter.pointPixelScale)
        let scale = min(1, maxSide / (max(rect.width, rect.height) * pixels))
        config.width = Int(rect.width * pixels * scale) & ~1
        config.height = Int(rect.height * pixels * scale) & ~1
        try await run(filter, config)
        restart = { [weak self] in try await self?.startViewer(area) }
        current = 0
        viewer = area
        print("Capturing \(area.appName) viewer \(rect)")
    }

    /// Set while sending Resolve's Video Clean Feed window (the exact picture, nothing to detect).
    private(set) var cleanFeed: (id: CGWindowID, crop: CGRect, side: CGFloat)?

    /// Sends Resolve's clean feed, cropped to the timeline's shape when Resolve letterboxes it.
    func startCleanFeed(_ window: SCWindow, aspect: Double?) async throws {
        let size = window.frame.size
        var crop = CGRect(origin: .zero, size: size)
        if let a = aspect, a > 0 {
            if size.width / size.height > a {
                let w = (size.height * a).rounded()
                crop = CGRect(x: ((size.width - w) / 2).rounded(), y: 0, width: w, height: size.height)
            } else {
                let h = (size.width / a).rounded()
                crop = CGRect(x: 0, y: ((size.height - h) / 2).rounded(), width: size.width, height: h)
            }
        }
        if let now = cleanFeed, now.id == window.windowID, now.crop == crop, now.side == maxSide, stream != nil { return }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.sourceRect = crop
        let pixels = CGFloat(filter.pointPixelScale)
        let scale = min(1, maxSide / (max(crop.width, crop.height) * pixels))
        config.width = Int(crop.width * pixels * scale) & ~1
        config.height = Int(crop.height * pixels * scale) & ~1
        try await run(filter, config)
        restart = { [weak self] in try await self?.startCleanFeed(window, aspect: aspect) }
        current = 0
        viewer = nil
        cleanFeed = (window.windowID, crop, maxSide)
        print("Capturing Resolve clean feed \(crop)")
    }

    /// Set while sending the Displayit screen filled by Premiere Pro / After Effects' Mercury Transmit: the app's name.
    private(set) var screenFeed: (app: String, crop: CGRect, side: CGFloat)?

    /// Sends the Displayit screen, cropped to the project's shape (the editor letterboxes it to fit).
    func startScreenFeed(_ display: SCDisplay, aspect: Double?, app: String) async throws {
        let size = display.frame.size
        var crop = CGRect(origin: .zero, size: size)
        if let a = aspect, a > 0 {
            if size.width / size.height > a {
                let w = (size.height * a).rounded()
                crop = CGRect(x: ((size.width - w) / 2).rounded(), y: 0, width: w, height: size.height)
            } else {
                let h = (size.width / a).rounded()
                crop = CGRect(x: 0, y: ((size.height - h) / 2).rounded(), width: size.width, height: h)
            }
        }
        if let now = screenFeed, now.app == app, now.crop == crop, now.side == maxSide, stream != nil { return }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = crop
        let pixels = CGFloat(filter.pointPixelScale)
        let scale = min(1, maxSide / (max(crop.width, crop.height) * pixels))
        config.width = Int(crop.width * pixels * scale) & ~1
        config.height = Int(crop.height * pixels * scale) & ~1
        try await run(filter, config)
        restart = { [weak self] in try await self?.startScreenFeed(display, aspect: aspect, app: app) }
        current = display.displayID
        viewer = nil
        screenFeed = (app, crop, maxSide)
        print("Capturing \(app) Mercury Transmit \(crop)")
    }

    private func run(_ filter: SCContentFilter, _ config: SCStreamConfiguration) async throws {
        cleanFeed = nil
        screenFeed = nil
        let previous = stream
        stream = nil
        try? await previous?.stopCapture()
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = false
        config.queueDepth = 3
        let s = SCStream(filter: filter, configuration: config, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixels = buffer.imageBuffer else { return }
        encode(CIImage(cvPixelBuffer: pixels))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        print("Capture stopped: \(error.localizedDescription)")
        // Usually the editor's window was closed: go back to sending a screen.
        if self.stream === stream {
            self.stream = nil
            viewer = nil
            cleanFeed = nil
            screenFeed = nil
            Task { @MainActor in
                if AppDelegate.autoOn, let id = virtualScreen?.displayID { try? await self.start(id) }
                self.onFallback?()
            }
        }
    }
}
let capture = Capture()

/// An extra, invisible screen, up to 4K and shaped like your timeline. Resolve's Clean Feed and Premiere / After Effects'
/// Mercury Transmit can play full-screen video on it, and Displayit sends only that screen.
var virtualScreen: CGVirtualDisplay?
func makeVirtualScreen() -> CGDirectDisplayID? {
    let descriptor = CGVirtualDisplayDescriptor()
    descriptor.setDispatchQueue(.main)
    descriptor.name = "Displayit"
    descriptor.maxPixelsWide = 3840
    descriptor.maxPixelsHigh = 3840
    descriptor.sizeInMillimeters = CGSize(width: 600, height: 338)
    descriptor.vendorID = 0x3D1
    descriptor.productID = 0x1
    descriptor.serialNum = 0x2   // new number: macOS forgets the old 1080p-only settings
    guard let display = CGVirtualDisplay(descriptor: descriptor) else { return nil }
    virtualScreen = display
    guard setVirtualShape(width: 3840, height: 2160) else { virtualScreen = nil; return nil }
    return display.displayID
}

private var virtualMode = CGSize.zero
/// Gives the Displayit screen the timeline's shape at up to 4K (3840 on the long side),
/// so Resolve's clean feed fills it edge to edge at full detail.
@discardableResult
func setVirtualShape(width: Int, height: Int) -> Bool {
    guard let display = virtualScreen, width > 0, height > 0 else { return false }
    let scale = min(1, 3840 / Double(max(width, height)))
    let size = CGSize(width: Double(Int(Double(width) * scale) & ~1), height: Double(Int(Double(height) * scale) & ~1))
    guard size != virtualMode else { return true }
    let settings = CGVirtualDisplaySettings()
    settings.hiDPI = 0
    settings.modes = [CGVirtualDisplayMode(width: UInt(size.width), height: UInt(size.height), refreshRate: 30)]
    guard display.apply(settings) else { print("Couldn't set the Displayit screen to \(size)"); return false }
    virtualMode = size
    // macOS offers the new size but keeps the old one in use: switch to it.
    let id = display.displayID
    func select(_ tries: Int) {
        let modes = (CGDisplayCopyAllDisplayModes(id, nil) as? [CGDisplayMode]) ?? []
        if let mode = modes.first(where: { $0.pixelWidth == Int(size.width) && $0.pixelHeight == Int(size.height) }) {
            var config: CGDisplayConfigRef?
            CGBeginDisplayConfiguration(&config)
            CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
            CGCompleteDisplayConfiguration(config, .forSession)
            print("Displayit screen: \(Int(size.width))×\(Int(size.height))")
        } else if tries > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { select(tries - 1) }
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { select(10) }
    return true
}

// MARK: - Local web server for the browser preview

func send(_ connection: NWConnection, _ status: String, _ type: String, _ body: Data, _ extra: String = "") {
    let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n"
        + "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\(extra)\r\n"
    connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
}

let pageURL = Bundle.main.url(forResource: "index", withExtension: "html")
    ?? URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("index.html")

func displayList() async -> [[String: Int]] {
    let list = testMode ? [] : ((try? await capture.displays()) ?? [])
    return list.map { ["id": Int($0.displayID), "width": $0.width, "height": $0.height,
                       "active": $0.displayID == capture.current ? 1 : 0] }
}

func handle(_ connection: NWConnection) {
    connection.start(queue: .global(qos: .userInteractive))
    readRequest(connection, Data())
}

/// Reads the whole request (headers and any body), then answers it.
private func readRequest(_ connection: NWConnection, _ soFar: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, done, error in
        var buffer = soFar
        if let data { buffer.append(data) }
        guard let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if done || error != nil || buffer.count > 16_384 { connection.cancel() } else { readRequest(connection, buffer) }
            return
        }
        let head = String(decoding: buffer[..<headEnd.lowerBound], as: UTF8.self)
        let length = head.components(separatedBy: "\r\n")
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
        let body = buffer[headEnd.upperBound...]
        if body.count < length {
            if length > 4_000_000 || done || error != nil { connection.cancel() } else { readRequest(connection, buffer) }
            return
        }
        respond(connection, head, Data(body.prefix(length)))
    }
}

private func respond(_ connection: NWConnection, _ head: String, _ body: Data) {
    let words = (head.components(separatedBy: "\r\n").first ?? "").components(separatedBy: " ")
    guard words.count >= 2, let url = URLComponents(string: words[1]) else { connection.cancel(); return }
    let method = words[0]
    let query = Dictionary((url.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    guard query["k"] == token else {
        send(connection, "403 Forbidden", "text/plain", Data("Scan the QR code again.".utf8)); return
    }
    switch (method, url.path) {
    case ("GET", "/"):
        send(connection, "200 OK", "text/html; charset=utf-8", (try? Data(contentsOf: pageURL)) ?? Data("index.html missing".utf8))
    case ("GET", "/icon.png"):
        let icon = Bundle.main.url(forResource: "icon", withExtension: "png").flatMap { try? Data(contentsOf: $0) } ?? Data()
        send(connection, "200 OK", "image/png", icon)
    case ("GET", "/manifest.json"):
        // Lets Android's "Add to Home screen" open Displayit full screen, like an app.
        let manifest: [String: Any] = [
            "name": "Displayit", "short_name": "Displayit", "display": "fullscreen", "orientation": "portrait",
            "background_color": "#000000", "theme_color": "#000000", "start_url": "/?k=\(token)",
            "icons": [["src": "/icon.png?k=\(token)", "sizes": "1024x1024", "type": "image/png", "purpose": "any"]]]
        send(connection, "200 OK", "application/manifest+json", (try? JSONSerialization.data(withJSONObject: manifest)) ?? Data())
    case ("GET", "/frame"):
        // Wait up to half a second for a new picture, so the phone gets it the moment it exists.
        var (jpeg, seq) = store.get()
        let waitUntil = Date().addingTimeInterval(0.5)
        while (jpeg.isEmpty || query["since"] == String(seq)), Date() < waitUntil {
            usleep(3_000)
            (jpeg, seq) = store.peek()
        }
        if jpeg.isEmpty || query["since"] == String(seq) {
            send(connection, "204 No Content", "text/plain", Data())
        } else {
            let info = store.infoText.isEmpty ? "" : "X-Info: \(store.infoText.replacingOccurrences(of: "×", with: "x").replacingOccurrences(of: "·", with: "-"))\r\n"
            send(connection, "200 OK", "image/jpeg", jpeg, "X-Seq: \(seq)\r\n\(info)")
        }
    case ("GET", "/meta"):
        send(connection, "200 OK", "application/json", (try? JSONEncoder().encode(store.currentMeta())) ?? Data("{}".utf8))
    case ("GET", "/audio"):
        let (pcm, end) = audioStore.read(from: Int(query["from"] ?? "") ?? 0)
        send(connection, pcm.isEmpty ? "204 No Content" : "200 OK", "application/octet-stream", pcm,
             "X-Pos: \(end)\r\nX-Rate: \(AudioStore.rate)\r\nX-Channels: 2\r\n")
    case ("POST", "/state"):
        if let state = try? JSONDecoder().decode(PhoneState.self, from: body) {
            store.setPhone(state)
            send(connection, "204 No Content", "text/plain", Data())
        } else {
            send(connection, "400 Bad Request", "text/plain", Data())
        }
    case ("GET", "/displays"), ("GET", "/select"):
        Task {
            if url.path == "/select", !testMode, let id = UInt32(query["id"] ?? "") { try? await capture.start(id) }
            let json = await displayList()
            send(connection, "200 OK", "application/json", (try? JSONSerialization.data(withJSONObject: json)) ?? Data("[]".utf8))
        }
    default:
        send(connection, "404 Not Found", "text/plain", Data())
    }
}

func localAddress() -> String {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return "localhost" }
    defer { freeifaddrs(list) }
    var found: [String: String] = [:]
    for item in sequence(first: list, next: { $0?.pointee.ifa_next }) {
        guard let i = item?.pointee, let address = i.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
        let name = String(cString: i.ifa_name)
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
        if name.hasPrefix("en") { found[name] = String(cString: host) }
    }
    return found.sorted { $0.key < $1.key }.first?.value ?? "localhost"
}

func qrImage(_ text: String) -> NSImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
          let cg = ciContext.createCGImage(image, from: image.extent) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: 240, height: 240))
}

final class ButtonHandler: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func fire() { action() }
}

// MARK: - Main window (SwiftUI, see MacUI.swift)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let link = "http://\(localAddress()):\(port)/?k=\(token)"
    var window: NSWindow!
    var displayIDs: [Int] = []
    var statusItem: NSStatusItem?
    var autoItem: NSMenuItem?
    var autoBusy = false
    var foundAspect = ""
    var lastFound: ViewerArea?
    var lastPlainLook = Date.distantPast
    var lockedExact = false
    var plainMisses = 0
    var holdSince = Date.distantPast
    let toast = Toast()
    lazy var model = MacModel(link: link, qr: qrImage(link))

    func applicationDidFinishLaunching(_ note: Notification) {
        let listener = try! NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = handle
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                DispatchQueue.main.async { self?.model.problem = "Can't start: \(error.localizedDescription). Is Displayit already open?" }
            }
        }
        listener.start(queue: .main)
        print("Link: \(link)")
        setupMenuBar()
        resolveInfo.onChange = { [weak self] in
            if resolveInfo.width > 0 { setVirtualShape(width: resolveInfo.width, height: resolveInfo.height) }
            Task { @MainActor in await self?.refreshDisplays() }
        }
        if !testMode { resolveInfo.start() }
        _ = activeEditor
        capture.onFallback = { [weak self] in Task { @MainActor in await self?.refreshDisplays() } }
        store.onPhoneState = { [weak self] state in
            self?.model.receive(state)
            Task { await capture.setMaxSide(CGFloat(state.quality)) }
        }
        model.autoOn = AppDelegate.autoOn
        model.actions = MacActions(
            cleanFeed: { [weak self] in self?.cleanFeedButton() },
            selectByHand: { [weak self] in self?.selectViewer() },
            wholeScreen: { [weak self] in self?.clearViewer() },
            setAuto: { [weak self] on in self?.setAuto(on) },
            pickDisplay: { [weak self] id in self?.pickDisplay(id) },
            audioMode: { [weak self] all in
                self?.model.allAudio = all
                Task { @MainActor in await audioCapture.changeSource(all) }
            })

        let host = NSHostingView(rootView: MacMainView(model: model))
        host.sizingOptions = [.intrinsicContentSize]
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 600),
                          styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Displayit"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.contentView = host
        window.center()
        window.setFrameAutosaveName("Displayit compact")
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()

        if testMode {
            startTestPattern()
        } else {
            Task { @MainActor in
                do {
                    if makeVirtualScreen() == nil {
                        print("Couldn't create the Displayit screen")
                        model.hint = "Couldn't add the Displayit screen. Sending your normal screen instead."
                    }
                    // Give macOS a moment to list the new screen.
                    try? await Task.sleep(for: .seconds(1))
                    if AppDelegate.autoOn {
                        if let id = virtualScreen?.displayID { try await capture.start(id) }
                        self.autoTick()
                    } else if let saved = ViewerArea.saved {
                        try await capture.startViewer(saved)
                    } else {
                        try await capture.start(CGMainDisplayID())
                    }
                    await refreshDisplays()
                } catch {
                    print("Capture failed: \(error)")
                    model.problem = CGPreflightScreenCaptureAccess()
                        ? "Can't capture the screen: \(error.localizedDescription)"
                        : "Allow Screen Recording for Displayit in System Settings, then reopen it."
                    if !CGPreflightScreenCaptureAccess() {
                        CGRequestScreenCaptureAccess()
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }
                }
            }
        }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.model.phoneConnected = store.phoneConnected
            self.model.audioStatus = audioCapture.statusText
            store.updateMeta()
            aeInfo.poll()
            let second = Int(Date().timeIntervalSince1970)
            if second % 2 == 0, !testMode { Task { @MainActor in await audioCapture.update() } }
            guard self.model.problem.isEmpty, !testMode else { return }
            if AppDelegate.autoOn {
                // Every second for After Effects (cheap edge check), every other second otherwise.
                if second % 2 == 0 || activeEditor.current == afterEffectsID { self.autoTick() }
            } else if let saved = ViewerArea.saved, capture.viewer == nil, second % 3 == 0 {
                // Pick the hand-picked viewer back up when the editor opens again.
                Task { @MainActor in
                    if (try? await capture.startViewer(saved)) != nil { await self.refreshDisplays() }
                }
            }
        }
    }

    @MainActor func refreshDisplays() async {
        let list = await displayList()
        displayIDs = list.map { $0["id"]! }
        var n = 0
        model.displays = list.map { d in
            if UInt32(d["id"]!) == virtualScreen?.displayID { return DisplayItem(id: d["id"]!, title: "Displayit screen") }
            n += 1
            return DisplayItem(id: d["id"]!, title: "Display \(n) (\(d["width"]!)×\(d["height"]!))")
        }
        model.activeDisplay = list.first(where: { $0["active"] == 1 })?["id"]
        model.cleanFeedOn = capture.cleanFeed != nil
        if capture.cleanFeed != nil {
            model.source = "DaVinci Resolve · clean feed (exact frame)"
        } else if let feed = capture.screenFeed {
            model.source = "\(feed.app) · Mercury Transmit (exact frame)"
        } else if let v = capture.viewer {
            let shape = AppDelegate.autoOn && !foundAspect.isEmpty ? " · \(foundAspect)" : ""
            model.source = v.bundleID == nil ? "Chosen screen area" : "\(v.appName) viewer\(shape)"
        } else if AppDelegate.autoOn {
            model.source = "Looking for the editor. Use Select by hand if needed."
        } else if let saved = ViewerArea.saved {
            model.source = "Whole screen until \(saved.appName) is on screen"
        } else {
            model.source = "Whole screen"
        }
        store.updateMeta()
    }

    func setAuto(_ on: Bool) {
        holdFrames = false
        AppDelegate.autoOn = on
        model.autoOn = on
        autoItem?.state = on ? .on : .off
        Task { @MainActor in await refreshDisplays() }
    }

    @objc func clearViewer() {
        setAuto(false)
        ViewerArea.saved = nil
        Task { @MainActor in
            do { try await capture.start(CGMainDisplayID()); model.problem = "" }
            catch { model.problem = error.localizedDescription }
            await refreshDisplays()
        }
    }

    @MainActor func alert(_ text: String) {
        let a = NSAlert()
        a.messageText = text
        a.runModal()
    }

    func pickDisplay(_ id: Int) {
        ViewerArea.saved = nil
        setAuto(false)
        Task { @MainActor in
            do { try await capture.start(UInt32(id)); model.problem = "" }
            catch { model.problem = error.localizedDescription }
            await refreshDisplays()
        }
    }

    func startTestPattern() {
        print("TEST MODE: sending a test pattern, not your screen.\nLocal: http://localhost:\(port)/?k=\(token)")
        var tick = 0
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            tick += 1
            let background = CIImage(color: CIColor(red: 0.2, green: 0.25, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 1080, height: 1920))
            let box = CIImage(color: CIColor(red: 1, green: 0.8, blue: 0.4)).cropped(to: CGRect(x: (tick * 20) % 900, y: 870, width: 180, height: 180))
            encode(box.composited(over: background))
        }
    }

    func applicationWillTerminate(_ notification: Notification) { resolveInfo.stop() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showMain()
        return true
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
