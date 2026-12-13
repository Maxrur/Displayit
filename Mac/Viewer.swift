// Choosing which part of the screen is the editor's video viewer.
import AppKit
import ScreenCaptureKit

/// Where the video is. With bundleID it is measured from the editor window's top-left corner
/// (so moving the window is fine); without, from the top-left of a whole display.
struct ViewerArea: Codable {
    var bundleID: String?
    var appName: String
    var rect: CGRect
    var windowSize: CGSize?
    var displayID: UInt32?

    static var saved: ViewerArea? {
        get { UserDefaults.standard.data(forKey: "viewer2").flatMap { try? JSONDecoder().decode(ViewerArea.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "viewer2") }
    }
}

let editorIDs = ["com.blackmagic-design.DaVinciResolve", "com.adobe.PremierePro", "com.adobe.AfterEffects.application"]

func isEditor(_ bundleID: String?) -> Bool {
    guard let bundleID else { return false }
    return editorIDs.contains { bundleID.hasPrefix($0) }
}

func appName(_ bundleID: String?) -> String {
    guard let bundleID else { return "Screen area" }
    if bundleID.contains("DaVinci") { return "DaVinci Resolve" }
    if bundleID.contains("PremierePro") { return "Premiere Pro" }
    if bundleID.contains("AfterEffects") { return "After Effects" }
    return "the editor"
}

/// The editor's main window that is on screen now, preferring one of the size it had when the viewer was chosen.
func editorWindow(_ bundleID: String, size: CGSize?) async throws -> SCWindow? {
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    let candidates = content.windows.filter {
        $0.owningApplication?.bundleIdentifier == bundleID && $0.windowLayer == 0 && $0.frame.width > 300 && $0.frame.height > 200
    }
    if let size, let same = candidates.first(where: { abs($0.frame.width - size.width) < 2 && abs($0.frame.height - size.height) < 2 }) {
        return same
    }
    return candidates.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
}

// MARK: - Finding the video automatically: the biggest area that changes while the video plays

/// Watches one display for about a second and returns the exact video frame, in display points.
/// Returns nil when nothing is playing.
func findMovingArea(on display: SCDisplay, excluding: [SCRunningApplication], within: CGRect? = nil,
                     aspect: (String, Double)? = nil) async -> (rect: CGRect, aspect: String)? {
    let filter = SCContentFilter(display: display, excludingApplications: excluding, exceptingWindows: [])
    let config = SCStreamConfiguration()
    // Look only at the editor window if we know it: sharper edges for the same work.
    let area = within?.intersection(CGRect(origin: .zero, size: display.frame.size)) ?? CGRect(origin: .zero, size: display.frame.size)
    guard area.width > 100, area.height > 100 else { return nil }
    let width = Int(min(960, area.width * CGFloat(filter.pointPixelScale)))
    let height = Int(Double(width) * area.height / area.width)
    config.sourceRect = area
    config.width = width
    config.height = height
    config.showsCursor = false

    // Quick check first: skip the full look when nothing on screen is moving.
    var frames: [[UInt8]] = []
    for i in 0..<10 {
        if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
            frames.append(gray(image, width, height))
        }
        if i == 1, frames.count == 2, frames[0] == frames[1] { return nil }
        try? await Task.sleep(for: .milliseconds(110))
    }
    guard let found = findFrame(frames: frames, width: width, height: height, aspect: aspect) else { return nil }
    let s = area.width / CGFloat(width)
    let rect = CGRect(x: area.minX + found.rect.minX * s, y: area.minY + found.rect.minY * s,
                      width: found.rect.width * s, height: found.rect.height * s)
    return (rect, found.aspect)
}

/// One look at the editor window: finds a frame of the project's exact shape on the viewer's plain background.
/// Works while paused. Returns the rect in display points.
/// Looks at the editor's own window, so it works even when another window covers part of it.
/// Returns the rect in the window's points.
func findPlainArea(in window: SCWindow, aspect: Double) async -> CGRect? {
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let area = CGRect(origin: .zero, size: window.frame.size)
    guard area.width > 100, area.height > 100 else { return nil }
    let width = Int(min(960, area.width * CGFloat(filter.pointPixelScale)))
    let height = Int(Double(width) * area.height / area.width)
    let config = SCStreamConfiguration()
    config.width = width
    config.height = height
    config.showsCursor = false
    guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
    let pixels = gray(image, width, height)
    let found = await Task.detached(priority: .utility) {
        findFramePlain(pixels, width: width, height: height, aspect: aspect)
    }.value
    guard let r = found?.rect else { return nil }
    let s = area.width / CGFloat(width)
    return CGRect(x: area.minX + r.minX * s, y: area.minY + r.minY * s, width: r.width * s, height: r.height * s)
}

/// Is the frame at `rect` (window points) still sitting on the viewer's plain background? Cheap: one small grab.
func plainAreaHolds(in window: SCWindow, rect: CGRect) async -> Bool {
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let area = CGRect(origin: .zero, size: window.frame.size)
    guard area.width > 100, area.height > 100 else { return false }
    let width = Int(min(960, area.width * CGFloat(filter.pointPixelScale)))
    let height = Int(Double(width) * area.height / area.width)
    let config = SCStreamConfiguration()
    config.width = width
    config.height = height
    config.showsCursor = false
    guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return true }
    let s = CGFloat(width) / area.width
    return framePlainHolds(gray(image, width, height), width: width, height: height,
                           rect: CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s))
}

// Look at Premiere's own pixels, not the desktop and other apps over it.
private func programMonitor(_ window: SCWindow) async -> CGRect? {
    let bounds = window.frame.size
    guard bounds.width >= 300, bounds.height >= 200 else { return nil }
    let config = SCStreamConfiguration()
    config.ignoreShadowsSingleWindow = true
    config.showsCursor = false
    let filter = SCContentFilter(desktopIndependentWindow: window)
    // Keep the narrow gutter between Premiere's rulers and the picture intact.
    // Converting a thumbnail back to points can include ruler ticks or clip a corner.
    let scale = CGFloat(filter.pointPixelScale)
    config.width = Int((bounds.width * scale).rounded())
    config.height = Int((bounds.height * scale).rounded())
    guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
    let width = image.width, height = image.height
    let rect = await Task.detached(priority: .utility) {
        premierePicture(gray(image,width,height),width:width,height:height)
    }.value
    guard let rect else { return nil }
    return rect.applying(CGAffineTransform(scaleX: bounds.width/CGFloat(width),
                                           y: bounds.height/CGFloat(height)))
}

private func gray(_ image: CGImage, _ width: Int, _ height: Int) -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: width * height)
    pixels.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return pixels
}

// MARK: - Automatic mode: keeps the stream on the editor's video frame, with no clicks

extension AppDelegate {
    /// The last video area found in each editor, so switching back is instant.
    static var lastArea: [String: ViewerArea] = [:]

    static var autoOn: Bool {
        get { UserDefaults.standard.object(forKey: "auto") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "auto") }
    }

    /// Runs every couple of seconds. While the editor is on screen and playing, it finds the frame
    /// and switches the stream to it; a new layout, Cmd+F or a project in another shape is picked up the next time it plays.
    func autoTick() {
        guard AppDelegate.autoOn, !autoBusy, !testMode else { return }
        autoBusy = true
        Task { @MainActor in
            defer { autoBusy = false }
            let resolveID = "com.blackmagic-design.DaVinciResolve"
            // Follow the editor you're working in: the frontmost one, or the last one you used.
            let target = activeEditor.current
            dbg("tick target=\(target ?? "nil")")
            let resolveRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: resolveID).isEmpty
            if target == resolveID || (target == nil && resolveRunning) {
                // Best case: Resolve's Video Clean Feed is on the Displayit screen. That window is the exact picture.
                if let feed = await resolveCleanFeedWindow(), feed.isOnScreen, AppDelegate.autoOn {
                    let changed = capture.cleanFeed?.id != feed.windowID
                    do { try await capture.startCleanFeed(feed, aspect: resolveInfo.shape?.1) } catch { print("Clean feed: \(error.localizedDescription)") }
                    holdFrames = false
                    if changed { await refreshDisplays() }
                    return
                }
                // Resolve hides the clean feed while it isn't the front app: keep the last picture until it's back.
                if capture.cleanFeed != nil, NSWorkspace.shared.frontmostApplication?.bundleIdentifier != resolveID { return }
                // Resolve is in front but there's no clean feed showing: use Resolve's own viewer instead.
                dbg("no clean feed")
                turnOnCleanFeedIfAllowed()
            }
            // Premiere Pro / After Effects with Mercury Transmit on the Displayit screen: the exact picture.
            if let target, target.hasPrefix("com.adobe"), let screenID = virtualScreen?.displayID,
               let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
               let screen = content.displays.first(where: { $0.displayID == screenID }),
               content.windows.contains(where: {
                   ($0.owningApplication?.bundleIdentifier ?? "").hasPrefix("com.adobe") && $0.isOnScreen
                       && $0.frame.insetBy(dx: -2, dy: -2).contains(screen.frame) }) {
                guard AppDelegate.autoOn else { return }
                let shape = target == afterEffectsID ? aeInfo.shape : nil
                let wasFeed = capture.screenFeed != nil
                do { try await capture.startScreenFeed(screen, aspect: shape?.1, app: appName(target)) } catch { print("Mercury Transmit: \(error.localizedDescription)") }
                holdFrames = false
                if !wasFeed { await refreshDisplays() }
                return
            }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
                  let editor = content.windows
                    .filter({ isEditor($0.owningApplication?.bundleIdentifier) && $0.windowLayer == 0 && $0.frame.width > 300
                              && (target == nil || $0.owningApplication?.bundleIdentifier == target)
                              && !isResolveSideWindow($0) })
                    .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
                  let display = content.displays.first(where: { $0.frame.contains(CGPoint(x: editor.frame.midX, y: editor.frame.midY)) })
            else { dbg("no editor window"); return }
            let bundle = editor.owningApplication?.bundleIdentifier ?? ""
            dbg("editor \(bundle) \(editor.frame) viewer=\(capture.viewer?.bundleID ?? "nil")")
            let shape = bundle == resolveID ? resolveInfo.shape : bundle == afterEffectsID ? aeInfo.shape : nil
            // After Effects' comp size isn't known yet: wait for it rather than guess the shape.
            if bundle == afterEffectsID, shape == nil { aeInfo.poll(force: true) }
            if bundle.hasPrefix("com.adobe.PremierePro") {
                // A panel resize, playhead or overlapping window must never become the video.
                let candidate = await programMonitor(editor)
                guard AppDelegate.autoOn, activeEditor.current == nil || activeEditor.current == bundle else { return }
                let now = capture.viewer
                let sameWindow = now?.bundleID == bundle && now?.windowSize == editor.frame.size
                guard let rect = candidate else {
                    if !sameWindow {
                        self.model.source = "Looking for Program Monitor. Use Select by hand if needed."
                    }
                    return
                }
                if sameWindow, now?.rect == rect {
                    lastFound = now
                    return
                }
                let area = ViewerArea(bundleID:bundle,appName:appName(bundle),rect:rect,windowSize:editor.frame.size,displayID:nil)
                if sameWindow, let old = now?.rect, old.intersects(rect), old.width < editor.frame.width*0.8 {
                    // A transient rectangle inside a moving image should not move an established crop.
                    if lastFound?.rect != rect { lastFound = area; return }
                }
                do {
                    holdFrames = false
                    try await capture.startViewer(area)
                    lastFound = area
                    foundAspect = "Program Monitor"
                    await refreshDisplays()
                } catch { model.source = "Select the Premiere picture by hand." }
                return
            }
            // Switched away from Resolve's clean feed (or another editor): show this editor's whole window
            // straight away, then narrow down to its video as soon as something plays.
            if capture.cleanFeed != nil || capture.screenFeed != nil || (capture.viewer != nil && capture.viewer?.bundleID != bundle) {
                // Back to an editor we've already found the video in (same window size): go straight there.
                if let known = AppDelegate.lastArea[bundle], known.windowSize == editor.frame.size {
                    foundAspect = shape?.0 ?? ""
                    try? await capture.startViewer(known)
                } else {
                    let whole = ViewerArea(bundleID: bundle, appName: appName(bundle), rect: CGRect(origin: .zero, size: editor.frame.size),
                                           windowSize: editor.frame.size, displayID: nil)
                    foundAspect = ""
                    // Keep the last picture on the phone until this editor's video is found (at most a few seconds).
                    holdFrames = true
                    holdSince = Date()
                    try? await capture.startViewer(whole)
                }
                await refreshDisplays()
            }
            let me = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
            let windowOnDisplay = editor.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            // Known shape (After Effects' comp): find it on the viewer's plain background, playing or paused.
            var exact = false
            var found: (rect: CGRect, aspect: String)?
            if bundle != resolveID, let shape {
                if lockedExact, let now = capture.viewer, now.bundleID == bundle, now.windowSize == editor.frame.size {
                    // Locked on the exact frame: just check its edges each second (cheap, so playback stays smooth).
                    if await plainAreaHolds(in: editor, rect: now.rect) {
                        plainMisses = 0
                        holdFrames = false
                        return
                    }
                    // Something changed (another comp, a zoom): never send a wrongly cropped picture meanwhile.
                    plainMisses += 1
                    if !holdFrames { holdFrames = true; holdSince = Date() }
                    if plainMisses < 2 { return }
                    lockedExact = false
                    lastPlainLook = .distantPast
                    if bundle == afterEffectsID { aeInfo.poll(force: true) }
                }
                // The full search is heavy (about a second of work): quickly right after a change, otherwise rarely.
                if Date().timeIntervalSince(lastPlainLook) > (holdFrames ? 1 : 5) {
                    lastPlainLook = Date()
                    if let rect = await findPlainArea(in: editor, aspect: shape.1) {
                        // Window points → display points, like the movement finder returns.
                        found = (rect.offsetBy(dx: windowOnDisplay.minX, dy: windowOnDisplay.minY), shape.0)
                        exact = true
                    }
                }
            }
            // While the frame is being found, the phone keeps the last good picture, for a few seconds at most.
            if holdFrames, Date().timeIntervalSince(holdSince) >= 4 { holdFrames = false }
            if found == nil, holdFrames, bundle != resolveID, shape != nil { return }
            if found == nil {
                // The exact frame is already locked: don't let movement guesses move it.
                if let now = capture.viewer, now.bundleID == bundle, now.windowSize == editor.frame.size, lockedExact { return }
                found = await findMovingArea(on: display, excluding: me, within: windowOnDisplay, aspect: shape)
            }
            guard AppDelegate.autoOn, let found else { return }

            let global = found.rect.offsetBy(dx: display.frame.minX, dy: display.frame.minY)
            let area = ViewerArea(bundleID: bundle, appName: appName(bundle),
                                  rect: global.offsetBy(dx: -editor.frame.minX, dy: -editor.frame.minY).integral,
                                  windowSize: editor.frame.size, displayID: nil)
            func same(_ a: ViewerArea?, _ b: ViewerArea) -> Bool {
                guard let a, a.bundleID == b.bundleID, a.windowSize == b.windowSize else { return false }
                return abs(a.rect.minX - b.rect.minX) < 6 && abs(a.rect.minY - b.rect.minY) < 6
                    && abs(a.rect.width - b.rect.width) < 6 && abs(a.rect.height - b.rect.height) < 6
            }
            // Already on this frame? Then leave the stream alone (no flicker on the phone).
            if same(capture.viewer, area) {
                lastFound = area
                if exact { lockedExact = true; plainMisses = 0; holdFrames = false }
                return
            }
            // Only move once two looks in a row agree, so a busy timeline panel can't make it jump about.
            let locked = capture.viewer.map { $0.rect.size != $0.windowSize ?? .zero } ?? false
            if locked, !exact, !same(lastFound, area) { lastFound = area; return }
            lockedExact = exact
            lastFound = area
            ViewerArea.saved = area
            AppDelegate.lastArea[bundle] = area
            foundAspect = found.aspect
            plainMisses = 0
            do { try await capture.startViewer(area) } catch { print("Auto: \(error.localizedDescription)") }
            holdFrames = false
            await refreshDisplays()
        }
    }

    @MainActor @objc func toggleAuto(_ sender: NSMenuItem) {
        holdFrames = false
        AppDelegate.autoOn.toggle()
        sender.state = AppDelegate.autoOn ? .on : .off
        model.autoOn = AppDelegate.autoOn
        Task { @MainActor in await refreshDisplays() }
    }
}

// MARK: - Full-screen overlay where you confirm or redraw the box, right on top of the editor

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

final class SelectView: NSView {
    let image: NSImage
    var box: NSRect? { didSet { needsDisplay = true; onChange?() } }
    var onChange: (() -> Void)?
    var onDone: ((Bool) -> Void)?
    private var start: NSPoint?

    init(image: NSImage, frame: NSRect) {
        self.image = image
        super.init(frame: frame)
        setAccessibilityLabel("Snapshot of your screen. Drag a box around the video.")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds)
        NSColor.black.withAlphaComponent(0.55).setFill()
        let shade = NSBezierPath(rect: bounds)
        if let box { shade.append(NSBezierPath(rect: box).reversed) }
        shade.fill()
        if let box {
            NSColor.systemBlue.setStroke()
            let edge = NSBezierPath(rect: box)
            edge.lineWidth = 3
            edge.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil) }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = convert(event.locationInWindow, from: nil)
        box = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
            .intersection(bounds)
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onDone?(true)   // Return
        case 53: onDone?(false)      // Escape
        default: super.keyDown(with: event)
        }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
}

/// A small floating message that also shows over full-screen apps.
final class Toast {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 64), styleMask: [.nonactivatingPanel, .borderless],
                        backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        let box = NSVisualEffectView(frame: panel.contentRect(forFrameRect: panel.frame))
        box.material = .hudWindow
        box.state = .active
        box.wantsLayer = true
        box.layer?.cornerRadius = 14
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.alignment = .center
        label.frame = box.bounds.insetBy(dx: 12, dy: 18)
        box.addSubview(label)
        panel.contentView = box
    }

    func show(_ text: String, on screen: NSScreen) {
        label.stringValue = text
        let f = screen.frame
        panel.setFrameOrigin(NSPoint(x: f.midX - 210, y: f.maxY - 140))
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }
}

extension AppDelegate {
    /// Menu bar icon, so you can choose the viewer without leaving the editor (even when it is full screen).
    func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "iphone.badge.play", accessibilityDescription: "Displayit")
            ?? NSImage(systemSymbolName: "rectangle.dashed", accessibilityDescription: "Displayit")
        let menu = NSMenu()
        let auto = NSMenuItem(title: "Find video automatically", action: #selector(toggleAuto(_:)), keyEquivalent: "")
        auto.target = self
        auto.state = AppDelegate.autoOn ? .on : .off
        menu.addItem(auto)
        autoItem = auto
        menu.addItem(withTitle: "Select viewer by hand…", action: #selector(selectViewerFromMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Send whole screen", action: #selector(clearViewer), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show QR code", action: #selector(showMain), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Displayit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    @objc func showMain() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc func selectViewer() { beginSelect(countdown: 3) }
    @objc func selectViewerFromMenu() { beginSelect(countdown: 1) }

    /// Hides Displayit, gives you time to bring the editor up and press Play, finds the moving video,
    /// then lets you confirm or redraw the box on top of the editor.
    func beginSelect(countdown: Int) {
        window.orderOut(nil)
        if countdown > 1 { NSApp.hide(nil) }
        Task { @MainActor in
            for left in stride(from: countdown, to: 0, by: -1) {
                toast.show("Show your editor and press Play… \(left)", on: screenUnderMouse())
                try? await Task.sleep(for: .seconds(1))
            }
            let screen = screenUnderMouse()
            toast.show("Looking for your video…", on: screen)
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                      let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CancellationError() }
                let me = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
                let found = await findMovingArea(on: display, excluding: me, aspect: resolveInfo.shape)?.rect
                let config = SCStreamConfiguration()
                let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
                config.width = Int(display.frame.width * CGFloat(filter.pointPixelScale))
                config.height = Int(display.frame.height * CGFloat(filter.pointPixelScale))
                config.showsCursor = false
                let shot = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                toast.hide()
                showOverlay(shot, display: display, screen: screen, found: found, windows: content.windows)
            } catch {
                toast.hide()
                showMain()
                alert("Couldn't look at the screen: \(error.localizedDescription)")
            }
        }
    }

    private func screenUnderMouse() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        let real = NSScreen.screens.filter {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) != virtualScreen?.displayID
        }
        return real.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    @MainActor private func showOverlay(_ shot: CGImage, display: SCDisplay, screen: NSScreen, found: CGRect?, windows: [SCWindow]) {
        let size = screen.frame.size
        let overlay = OverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        overlay.level = .screenSaver
        overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        overlay.isReleasedWhenClosed = false
        overlay.setFrame(screen.frame, display: false)

        let view = SelectView(image: NSImage(cgImage: shot, size: size), frame: NSRect(origin: .zero, size: size))
        if let found {   // display points are top-down; the view is bottom-up
            view.box = NSRect(x: found.minX, y: size.height - found.maxY, width: found.width, height: found.height)
        }

        let banner = NSStackView()
        banner.orientation = .horizontal
        banner.spacing = 10
        banner.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 10)
        banner.wantsLayer = true
        banner.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        banner.layer?.cornerRadius = 12
        let label = NSTextField(labelWithString: found == nil
            ? "Couldn't spot moving video. Drag a box around the viewer."
            : "Found your video. Press Return to use it, or drag a new box.")
        label.textColor = .white
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        let cancel = NSButton(title: "Cancel", target: nil, action: nil)
        let use = NSButton(title: "Use this area", target: nil, action: nil)
        use.bezelColor = .controlAccentColor
        use.isEnabled = found != nil
        [label, cancel, use].forEach { banner.addArrangedSubview($0) }
        banner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(banner)
        NSLayoutConstraint.activate([
            banner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            banner.topAnchor.constraint(equalTo: view.topAnchor, constant: 48)
        ])
        view.onChange = { use.isEnabled = (view.box?.width ?? 0) > 20 && (view.box?.height ?? 0) > 20 }

        overlay.contentView = view
        overlay.makeKeyAndOrderFront(nil)
        overlay.makeFirstResponder(view)
        NSApp.activate()

        let finish: (Bool) -> Void = { [weak self] ok in
            overlay.orderOut(nil)
            guard let self else { return }
            guard ok, let box = view.box, box.width > 20, box.height > 20 else { self.showMain(); return }
            // Box on the display, top-down points, then in global screen points.
            let local = CGRect(x: box.minX, y: size.height - box.maxY, width: box.width, height: box.height)
            let global = local.offsetBy(dx: display.frame.minX, dy: display.frame.minY)
            let area: ViewerArea
            if let editor = windows.first(where: {
                isEditor($0.owningApplication?.bundleIdentifier) && $0.windowLayer == 0 && $0.frame.contains(CGPoint(x: global.midX, y: global.midY))
            }) {
                area = ViewerArea(bundleID: editor.owningApplication?.bundleIdentifier,
                                  appName: appName(editor.owningApplication?.bundleIdentifier),
                                  rect: global.offsetBy(dx: -editor.frame.minX, dy: -editor.frame.minY).integral,
                                  windowSize: editor.frame.size, displayID: nil)
            } else {
                area = ViewerArea(bundleID: nil, appName: "Screen area", rect: local.integral, windowSize: nil, displayID: display.displayID)
            }
            holdFrames = false
            ViewerArea.saved = area
            AppDelegate.autoOn = false
            self.autoItem?.state = .off
            self.model.autoOn = false
            Task { @MainActor in
                do { try await capture.startViewer(area) } catch { self.alert(error.localizedDescription) }
                await self.refreshDisplays()
            }
        }
        view.onDone = finish
        let useHandler = ButtonHandler { finish(true) }
        let cancelHandler = ButtonHandler { finish(false) }
        use.target = useHandler
        use.action = #selector(ButtonHandler.fire)
        cancel.target = cancelHandler
        cancel.action = #selector(ButtonHandler.fire)
        objc_setAssociatedObject(view, "handlers", [useHandler, cancelHandler], .OBJC_ASSOCIATION_RETAIN)
    }
}

// MARK: - DaVinci Resolve's timeline settings (Studio's external scripting)

/// Runs resolve_info.py, which asks Resolve for the current timeline's size and frame rate.
final class ResolveInfo {
    private(set) var width = 0, height = 0
    private(set) var fps = 0.0
    private(set) var timeline = ""
    private(set) var state = "starting"
    var onChange: (() -> Void)?
    private var process: Process?

    /// The timeline's exact shape, when known.
    var shape: (String, Double)? {
        guard width > 0, height > 0 else { return nil }
        return ("\(width)×\(height)", Double(width) / Double(height))
    }

    var summary: String {
        guard state == "ok", width > 0 else { return "" }
        let rate = fps == fps.rounded() ? String(Int(fps)) : String(format: "%.3g", fps)
        return "\(width)×\(height) · \(rate) fps"
    }

    func start() {
        guard let script = Bundle.main.url(forResource: "resolve_info", withExtension: "py") else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", script.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        var buffer = Data()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            buffer.append(handle.availableData)
            while let end = buffer.firstIndex(of: 10) {
                let line = buffer[..<end]
                buffer.removeSubrange(...end)
                guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                DispatchQueue.main.async { self?.update(json) }
            }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.start() }   // restart if it stops
        }
        try? p.run()
        process = p
    }

    func stop() {
        process?.terminationHandler = nil
        process?.terminate()
    }

    private(set) var timecode = ""
    private(set) var timecodeAt = Date.distantPast

    private func update(_ json: [String: Any]) {
        let tc = json["timecode"] as? String ?? ""
        if tc != timecode { timecode = tc; timecodeAt = Date() }
        let before = (state, width, height, fps, timeline)
        state = json["state"] as? String ?? "unknown"
        width = json["width"] as? Int ?? 0
        height = json["height"] as? Int ?? 0
        fps = json["fps"] as? Double ?? 0
        timeline = json["timeline"] as? String ?? ""
        store.setInfo(summary)
        store.updateMeta()
        if before != (state, width, height, fps, timeline) { onChange?() }   // timecode alone isn't worth a UI refresh
    }
}
let resolveInfo = ResolveInfo()

// MARK: - Resolve's Video Clean Feed on the Displayit screen: the exact frame, no detection

/// Resolve's clean-feed window, if Resolve is sending it to the Displayit screen.
/// Resolve's splash screen and Project Manager: never the picture to send (the edit page window has the project's name).
func isResolveSideWindow(_ w: SCWindow) -> Bool {
    guard w.owningApplication?.bundleIdentifier == "com.blackmagic-design.DaVinciResolve" else { return false }
    let title = w.title ?? ""
    return title.isEmpty || title == "Project Manager"
}

func resolveCleanFeedWindow() async -> SCWindow? {
    guard let id = virtualScreen?.displayID else { return nil }
    let screen = CGDisplayBounds(id)
    guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return nil }
    // Resolve keeps the clean feed window at the screen's old size for a while after the screen changes shape,
    // so match it by its corner and a big size rather than an exact fit.
    return content.windows.first {
        $0.owningApplication?.bundleIdentifier == "com.blackmagic-design.DaVinciResolve" && $0.windowLayer >= 1000
            && abs($0.frame.minX - screen.minX) < 2 && abs($0.frame.minY - screen.minY) < 2
            && $0.frame.width >= screen.width * 0.5 && $0.frame.height >= screen.height * 0.5
    }
}

private var lastCleanFeedTry = Date.distantPast

/// Picks Workspace › Video Clean Feed › Displayit in Resolve. Needs Accessibility permission for Displayit.
func turnOnCleanFeed(completion: (@Sendable (Bool) -> Void)? = nil) {
    lastCleanFeedTry = Date()
    let source = """
        tell application "System Events"
            set p to first process whose bundle identifier is "com.blackmagic-design.DaVinciResolve"
            click menu item "Displayit" of menu 1 of menu item "Video Clean Feed" of menu 1 of menu bar item "Workspace" of menu bar 1 of p
        end tell
        """
    DispatchQueue.global().async {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { print("Clean feed menu: \(error)") }
        DispatchQueue.main.async { completion?(error == nil) }
    }
}

/// Once Displayit may use Accessibility, it turns the clean feed on by itself whenever Resolve is open.
func turnOnCleanFeedIfAllowed() {
    dbg("clean feed try: trusted=\(AXIsProcessTrusted()) screen=\(virtualScreen != nil) since=\(Int(Date().timeIntervalSince(lastCleanFeedTry)))")
    guard AXIsProcessTrusted(), virtualScreen != nil, Date().timeIntervalSince(lastCleanFeedTry) > 20,
          NSRunningApplication.runningApplications(withBundleIdentifier: "com.blackmagic-design.DaVinciResolve").first?.isFinishedLaunching == true
    else { return }
    turnOnCleanFeed()
}

extension AppDelegate {
    @MainActor @objc func cleanFeedButton() {
        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            alert("""
                Allow Displayit in System Settings › Privacy & Security › Accessibility, then press this button again.

                Or do it by hand in Resolve: Workspace › Video Clean Feed › Displayit.
                """)
            return
        }
        turnOnCleanFeed { [weak self] ok in MainActor.assumeIsolated {
            if !ok { self?.alert("Couldn't reach Resolve's menu. In Resolve choose Workspace › Video Clean Feed › Displayit.") }
            self?.autoTick() }
        }
    }
}


// MARK: - Which editor you're using

/// Remembers the editor that was last in front, so switching to Finder or Displayit doesn't change the source.
final class ActiveEditor {
    private(set) var current: String?
    init() {
        if let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, isEditor(front) { current = front }
        else {
            // No editor in front: follow the one whose window is nearest the front (the list is front to back).
            let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
            current = windows.lazy
                .filter { ($0[kCGWindowLayer as String] as? Int) == 0 }
                .compactMap { ($0[kCGWindowOwnerPID as String] as? pid_t).flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier } }
                .first(where: { isEditor($0) })
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if let id = app?.bundleIdentifier, isEditor(id), id != self?.current {
                self?.current = id
                print("Editor in use: \(appName(id))")
                // Give the Displayit screen this editor's shape again (the other editor may have changed it).
                if id == afterEffectsID, aeInfo.width > 0 { _ = setVirtualShape(width: aeInfo.width, height: aeInfo.height) }
                else if id == "com.blackmagic-design.DaVinciResolve" {
                    _ = resolveInfo.width > 0 ? setVirtualShape(width: resolveInfo.width, height: resolveInfo.height)
                                              : setVirtualShape(width: 3840, height: 2160)
                }
                if let d = NSApp.delegate as? AppDelegate {
                    // A hand-picked area belongs to the editor it was picked in: in another editor, find the video again.
                    if !AppDelegate.autoOn, let picked = ViewerArea.saved?.bundleID, picked != id {
                        AppDelegate.autoOn = true
                        d.autoItem?.state = .on
                        d.model.autoOn = true
                        print("Finding the video automatically again (switched away from the hand-picked editor)")
                    }
                    d.lastPlainLook = .distantPast   // look for the frame straight away in the editor just switched to
                    d.autoTick()
                }
            }
        }
    }
}
let activeEditor = ActiveEditor()

// MARK: - After Effects' active composition (size, frame rate, name, time)

let afterEffectsID = "com.adobe.AfterEffects.application"

/// Asks After Effects about the active composition through its own scripting (DoScript), while the
/// picture is still: running a script during playback could interrupt After Effects' preview.
final class AEInfo {
    private(set) var name = "", width = 0, height = 0, fps = 0.0, timecode = ""
    private(set) var timecodeAt = Date.distantPast
    private var busy = false
    private var last = Date.distantPast
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("displayit-ae.txt")

    var shape: (String, Double)? {
        guard width > 0, height > 0 else { return nil }
        return ("\(width)×\(height)", Double(width) / Double(height))
    }

    /// Called every second from the main timer.
    func poll(force: Bool = false) {
        guard !busy, force || activeEditor.current == afterEffectsID, force || !store.playing || width == 0,
              Date().timeIntervalSince(last) > (force ? 0.5 : 1.5),
              !NSRunningApplication.runningApplications(withBundleIdentifier: afterEffectsID).isEmpty else { return }
        busy = true
        last = Date()
        let path = file.path.replacingOccurrences(of: "'", with: "")
        let js = "var f = new File('\(path)'); f.open('w'); var c = app.project.activeItem; "
            + "f.write(c instanceof CompItem ? c.width + '|' + c.height + '|' + c.frameRate + '|' + timeToCurrentFormat(c.time, c.frameRate) + '|' + c.name : 'none'); f.close();"
        let source = "tell application id \"\(afterEffectsID)\" to DoScript \"\(js.replacingOccurrences(of: "\"", with: "\\\""))\""
        DispatchQueue.global().async { [self] in
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            if let error { print("After Effects info: \(error)") }
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            DispatchQueue.main.async { [self] in
                busy = false
                // width|height|fps|timecode|name (the name may itself contain "|")
                let parts = text.components(separatedBy: "|")
                guard parts.count >= 5, let w = Int(parts[0]), let h = Int(parts[1]) else { return }
                let newName = parts[4...].joined(separator: "|")
                let changed = newName != name || w != width || h != height
                name = newName
                width = w
                height = h
                fps = Double(parts[2]) ?? 0
                if parts[3] != timecode { timecode = parts[3]; timecodeAt = Date() }
                if changed { print("After Effects: \(name) \(width)×\(height) @ \(fps)") }
                store.updateMeta()
                if changed, width > 0 { setVirtualShape(width: width, height: height) }
                if changed, let d = NSApp.delegate as? AppDelegate {
                    // New comp: look for its frame straight away.
                    Task { @MainActor in
                        d.lockedExact = false
                        d.lastPlainLook = .distantPast
                        await d.refreshDisplays()
                        d.autoTick()
                    }
                }
            }
        }
    }
}
let aeInfo = AEInfo()

func dbg(_ s: String) { if ProcessInfo.processInfo.environment["DISPLAYIT_DEBUG"] != nil { print("[dbg] " + s) } }
