// The Mac window: connect, see what's being sent, and a few controls. One tidy column.
import AppKit
import SwiftUI

struct DisplayItem: Identifiable, Equatable {
    let id: Int
    let title: String
}

struct MacActions {
    var cleanFeed: @MainActor () -> Void = {}
    var selectByHand: @MainActor () -> Void = {}
    var wholeScreen: @MainActor () -> Void = {}
    var setAuto: @MainActor (Bool) -> Void = { _ in }
    var pickDisplay: @MainActor (Int) -> Void = { _ in }
    var audioMode: @MainActor (Bool) -> Void = { _ in }
}

@MainActor
final class MacModel: ObservableObject {
    let link: String
    let qr: NSImage?
    @Published var problem = ""
    @Published var hint = ""
    @Published var phoneConnected = false
    @Published var autoOn = true
    @Published var allAudio = false
    @Published var audioStatus = "Waiting for phone audio"
    @Published var displays: [DisplayItem] = []
    @Published var activeDisplay: Int?
    @Published var cleanFeedOn = false
    @Published var resolveRunning = false
    @Published var source = "Starting…"
    @Published var meta = Meta()
    var actions = MacActions()
    private var timer: Timer?

    init(link: String, qr: NSImage?) {
        self.link = link
        self.qr = qr
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        let m = store.currentMeta()
        // Only what the window shows, so it doesn't redraw on every frame of timecode.
        var shown = m
        shown.timecode = ""
        shown.playing = false
        if shown != meta { meta = shown }
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.blackmagic-design.DaVinciResolve").isEmpty
        if running != resolveRunning { resolveRunning = running }
    }

    func receive(_ state: PhoneState) {}
}

struct MacMainView: View {
    @ObservedObject var model: MacModel

    var body: some View {
        VStack(spacing: 10) {
            header
            if !model.problem.isEmpty {
                Label(model.problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(.orange)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .glass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            connectCard
            nowCard
            controls
            Text(copyrightNotice)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
                .padding(.top, 2)
        }
        .padding(.horizontal, 22)
        .padding(.top, 32)
        .padding(.bottom, 16)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .background(background)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private var background: some View {
        LinearGradient(colors: [Color(white: 0.11), Color(white: 0.05)], startPoint: .top, endPoint: .bottom)
            .overlay(alignment: .top) {
                RadialGradient(colors: [Color.accentColor.opacity(0.18), .clear], center: .top, startRadius: 0, endRadius: 320)
            }
            .ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 10) {
            LogoMark().frame(width: 34, height: 34)
            Text("Displayit").font(.system(size: 20, weight: .bold, design: .rounded))
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(model.phoneConnected ? Color.green : Color.orange).frame(width: 7, height: 7)
                Text(model.phoneConnected ? "Phone live" : "Waiting").font(.system(size: 11, weight: .semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .glassCapsule()
        }
    }

    private var connectCard: some View {
        HStack(spacing: 16) {
            if let qr = model.qr {
                Image(nsImage: qr).interpolation(.none).resizable()
                    .frame(width: 112, height: 112)
                    .padding(8)
                    .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel("QR code for opening the preview in your phone browser")
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Scan with your camera").font(.system(size: 14, weight: .semibold))
                Text("Use the same Wi-Fi. Open in Safari or Chrome and tap Start preview.")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.link, forType: .string)
                } label: {
                    Label("Copy link", systemImage: "link").font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10).frame(height: 26)
                }
                .buttonStyle(.plain)
                .glassCapsule(interactive: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .glass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// What's going to the phone right now.
    private var nowCard: some View {
        let m = model.meta
        let fps = m.fps > 0 ? " · " + (m.fps == m.fps.rounded() ? String(Int(m.fps)) : String(format: "%.3f", m.fps)) + " fps" : ""
        return VStack(alignment: .leading, spacing: 10) {
            Text("NOW SENDING").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.45))
            VStack(alignment: .leading, spacing: 3) {
                Text(m.sequence.isEmpty ? m.app : "\(m.app) · \(m.sequence)")
                    .font(.system(size: 15, weight: .semibold)).lineLimit(1)
                if m.width > 0 {
                    Text(verbatim: "\(m.width)×\(m.height)\(fps)").font(.system(size: 12).monospacedDigit()).foregroundStyle(.white.opacity(0.65))
                }
                Text(model.source).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)).lineLimit(2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var controls: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Picker("Share audio", selection: Binding(get: { model.allAudio }, set: { model.actions.audioMode($0) })) {
                    Text("Editors only").tag(false)
                    Text("All Mac audio").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented)
                Text(model.audioStatus).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
            if model.resolveRunning {
                Button { model.actions.cleanFeed() } label: {
                    Label(model.cleanFeedOn ? "Resolve clean feed on" : "Use Resolve clean feed",
                          systemImage: model.cleanFeedOn ? "checkmark.circle.fill" : "sparkles.tv")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity).frame(height: 34)
                }
                .buttonStyle(.plain)
                .background(model.cleanFeedOn ? Color.green.opacity(0.3) : Color.accentColor.opacity(0.8), in: Capsule())
            }
            HStack {
                Text("Find the video automatically").font(.system(size: 12))
                Spacer()
                Toggle("", isOn: Binding(get: { model.autoOn }, set: { model.actions.setAuto($0) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
            .padding(.horizontal, 14).frame(height: 38)
            .glass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack(spacing: 8) {
                small("Select by hand", "viewfinder") { model.actions.selectByHand() }
                small("Whole screen", "display") { model.actions.wholeScreen() }
            }
        }
    }

    private func small(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.system(size: 12, weight: .medium))
                .frame(maxWidth: .infinity).frame(height: 32)
        }
        .buttonStyle(.plain)
        .glassCapsule(interactive: true)
    }
}
