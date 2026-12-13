// Mac preview settings and UI components.
import SwiftUI
import ImageIO

// MARK: - What to show

enum Platform: String, CaseIterable, Identifiable {
    case none = "None", instagram = "Instagram", youtube = "YouTube", facebook = "Facebook"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .none: "nosign"
        case .instagram: "camera"
        case .youtube: "play.rectangle.fill"
        case .facebook: "f.square"
        }
    }
    var looks: [Look] {
        switch self {
        case .none: [.clean]
        case .instagram: [.reel, .story, .post, .carousel]
        case .youtube: [.shorts, .youtube]
        case .facebook: [.facebook]
        }
    }
}

enum Look: String, CaseIterable, Identifiable, Codable {
    case reel, story, post, carousel, shorts, youtube, facebook, clean
    var id: String { rawValue }
    var platform: Platform {
        switch self {
        case .reel, .story, .post, .carousel: .instagram
        case .shorts, .youtube: .youtube
        case .facebook: .facebook
        case .clean: .none
        }
    }
    var title: String {
        switch self {
        case .reel: "Reel"
        case .story: "Story"
        case .post: "Post"
        case .carousel: "Carousel"
        case .shorts: "Shorts"
        case .youtube: "Video"
        case .facebook: "Reel"
        case .clean: "Clean"
        }
    }
    /// Full-screen vertical video looks, where a platform safe zone makes sense.
    var isVertical: Bool { [.reel, .story, .shorts, .facebook].contains(self) }
    /// Parts of a 9:16 frame covered by the app's buttons and text: top, left, bottom, right.
    var covered: (CGFloat, CGFloat, CGFloat, CGFloat) {
        switch self {
        case .story: (0.14, 0.05, 0.18, 0.05)
        case .shorts: (0.12, 0.05, 0.30, 0.18)
        case .facebook: (0.10, 0.05, 0.30, 0.15)
        default: (0.10, 0.05, 0.30, 0.17)
        }
    }
}

enum Guide: String, CaseIterable, Identifiable {
    case fps, app, sequence, format, safe, thirds, center, grid
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fps: "Frame rate"
        case .app: "App"
        case .sequence: "Sequence name"
        case .format: "Format"
        case .safe: "Safe zones"
        case .thirds: "Thirds grid"
        case .center: "Center mark"
        case .grid: "Grid 4 × 4"
        }
    }
    var icon: String {
        switch self {
        case .fps: "speedometer"
        case .app: "macwindow"
        case .sequence: "film.stack"
        case .format: "aspectratio"
        case .safe: "rectangle.inset.filled"
        case .thirds: "squareshape.split.3x3"
        case .center: "plus.viewfinder"
        case .grid: "grid"
        }
    }
    var isBadge: Bool { [.fps, .app, .sequence, .format].contains(self) }
}

/// The sample account shown in the preview. Everything is editable on the phone.
struct Profile: Codable, Equatable {
    var username = "yourname"
    var name = "Your Name"
    var verified = true
    var caption = "Chasing the last light ✨ #sunset"
    var music = "Original audio"
    var bio = "Film editor\nNew work every week"
    var link = "yoursite.com"
    var ago = "2h"
    var likedBy = "a_friend"
    var likes = "12.4K"
    var comments = "318"
    var reposts = "86"
    var shares = "1,204"
    var saves = "515"
    var posts = "128"
    var followers = "24.6K"
    var following = "412"
}

/// What the phone is showing; it sends this to the Mac so the Mac preview matches.
struct PhoneState: Codable, Equatable {
    var look: Look = .reel
    var guides: [String] = []
    var fill = true
    var profile = Profile()
    var photo: Data?   // small JPEG
    /// Longest side of the picture the Mac sends, in pixels.
    var quality = 1920
}

/// How sharp the picture from the Mac is. Sharper costs more Wi-Fi, so it can lag on a busy network.
enum StreamQuality: Int, CaseIterable, Identifiable {
    case smooth = 1280, hd = 1920, max = 2880
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .smooth: "Smooth"
        case .hd: "HD"
        case .max: "Max (4K source)"
        }
    }
    var detail: String {
        switch self {
        case .smooth: "Up to 1280 px. Least delay; best on busy Wi-Fi."
        case .hd: "Up to 1920 px. A good balance."
        case .max: "Up to 2880 px, as sharp as your iPhone's screen can show. Needs strong Wi-Fi."
        }
    }
}

/// Live details from the Mac about what it is sending.
struct Meta: Codable, Equatable {
    var app = ""
    var sequence = ""
    var width = 0
    var height = 0
    var fps = 0.0
    var timecode = ""
    var playing = false
}

func decodeImage(_ data: Data?) -> CGImage? {
    guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

// MARK: - Glass

extension View {
    /// Liquid Glass where the system has it, frosted material before that.
    @ViewBuilder func glass<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(macOS 26, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(.white.opacity(0.18), lineWidth: 0.7))
        }
    }
    func glassCapsule(interactive: Bool = false) -> some View { glass(in: Capsule(), interactive: interactive) }
}

// MARK: - Bits

let copyrightNotice = "© 2026 Masrur Ahmed. All rights reserved."

// MARK: - The Displayit logo, drawn in code so it stays sharp at every size

/// Three glass panels growing towards a frosted front panel with a soft play arrow, on a dark squircle.
struct LogoMark: View {
    /// true: fill the whole square (the launcher masks the corners).
    var fullBleed = false

    var body: some View {
        GeometryReader { geo in
            let u = min(geo.size.width, geo.size.height)
            ZStack {
                tile(u)
                panels(u)
            }
            .frame(width: u, height: u)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("Displayit logo")
    }

    @ViewBuilder private func tile(_ u: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: fullBleed ? 0 : u * 0.235, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [Color(white: 0.2), Color(white: 0.085), Color(white: 0.045)],
                                      startPoint: .top, endPoint: .bottom))
            // Soft light pooling in the middle
            RadialGradient(colors: [Color(white: 0.16).opacity(0.7), .clear], center: .init(x: 0.5, y: 0.42),
                           startRadius: 0, endRadius: u * 0.55)
                .clipShape(shape)
            if !fullBleed {
                // Glass bevel: bright rim on top, fading round the sides
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0.08), .white.opacity(0.02), .white.opacity(0.10)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: u * 0.007)
                shape.inset(by: u * 0.012).strokeBorder(.black.opacity(0.6), lineWidth: u * 0.01).blur(radius: u * 0.006)
            }
        }
    }

    private func panels(_ u: CGFloat) -> some View {
        // Positions are fractions of the tile, measured from the original artwork.
        ZStack(alignment: .topLeading) {
            // Back panel
            RoundedRectangle(cornerRadius: u * 0.05, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.78), Color(white: 0.62), Color(white: 0.55)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: u * 0.05, style: .continuous).fill(.white.opacity(0.15)).blur(radius: u * 0.01).padding(u * 0.01))
                .frame(width: u * 0.12, height: u * 0.30)
                .offset(x: u * 0.225, y: u * 0.345)
            // Middle panel
            RoundedRectangle(cornerRadius: u * 0.06, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.95), Color(white: 0.86), Color(white: 0.76)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: u * 0.165, height: u * 0.455)
                .shadow(color: .black.opacity(0.55), radius: u * 0.025, x: -u * 0.012)
                .offset(x: u * 0.315, y: u * 0.265)
            // Front glass panel
            front(u)
                .frame(width: u * 0.30, height: u * 0.68)
                .shadow(color: .black.opacity(0.6), radius: u * 0.03, x: -u * 0.015)
                .offset(x: u * 0.445, y: u * 0.15)
        }
        .frame(width: u, height: u, alignment: .topLeading)
    }

    private func front(_ u: CGFloat) -> some View {
        let shape = Slab(slant: 0.06, radius: u * 0.065)
        return ZStack {
            shape.fill(LinearGradient(colors: [Color(white: 0.30), Color(white: 0.10), Color(white: 0.04)], startPoint: .leading, endPoint: .trailing))
            // Frosted silver on the left half
            LinearGradient(colors: [Color(white: 0.75).opacity(0.7), .clear], startPoint: .leading, endPoint: .init(x: 0.55, y: 0.5))
                .blur(radius: u * 0.02).clipShape(shape)
            // The blurred white play arrow coming in from the left edge
            PlayWedge()
                .fill(LinearGradient(colors: [.white, Color(white: 0.9), Color(white: 0.6)], startPoint: .leading, endPoint: .trailing))
                .blur(radius: u * 0.028)
                .clipShape(shape)
            // Smoked top-left and bottom-left corners
            LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .topLeading, endPoint: .init(x: 0.6, y: 0.33))
                .blur(radius: u * 0.01).clipShape(shape)
            LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .bottomLeading, endPoint: .init(x: 0.6, y: 0.68))
                .blur(radius: u * 0.01).clipShape(shape)
            // Warm amber light along the right edge
            ZStack {
                Ellipse().fill(Color(red: 0.95, green: 0.62, blue: 0.28))
                    .frame(width: u * 0.05, height: u * 0.2)
                    .blur(radius: u * 0.016)
                    .offset(x: u * 0.13, y: u * 0.03)
                Ellipse().fill(Color(red: 1, green: 0.85, blue: 0.6))
                    .frame(width: u * 0.014, height: u * 0.1)
                    .blur(radius: u * 0.006)
                    .offset(x: u * 0.14, y: u * 0.03)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(shape)
            // Glass rim: bright and soft, fading towards the bottom right
            shape.stroke(.white.opacity(0.45), lineWidth: u * 0.018).blur(radius: u * 0.01)
            shape.stroke(LinearGradient(colors: [.white, .white.opacity(0.9), .white.opacity(0.35), .white.opacity(0.6)],
                                        startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: u * 0.0075)
        }
        .compositingGroup()
    }
}

/// A rounded panel whose right side is a little shorter than its left (a hint of perspective).
struct Slab: Shape {
    var slant: CGFloat
    var radius: CGFloat
    func path(in r: CGRect) -> Path {
        let inset = r.height * slant
        let tl = CGPoint(x: r.minX, y: r.minY), tr = CGPoint(x: r.maxX, y: r.minY + inset)
        let br = CGPoint(x: r.maxX, y: r.maxY - inset), bl = CGPoint(x: r.minX, y: r.maxY)
        var p = Path()
        p.move(to: CGPoint(x: (tl.x + tr.x) / 2, y: (tl.y + tr.y) / 2))
        p.addArc(tangent1End: tr, tangent2End: br, radius: radius)
        p.addArc(tangent1End: br, tangent2End: bl, radius: radius)
        p.addArc(tangent1End: bl, tangent2End: tl, radius: radius)
        p.addArc(tangent1End: tl, tangent2End: tr, radius: radius)
        p.closeSubpath()
        return p
    }
}

/// The play-arrow light inside the front panel.
struct PlayWedge: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX - r.width * 0.15, y: r.minY + r.height * 0.14))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.74, y: r.midY + r.height * 0.02))
        p.addLine(to: CGPoint(x: r.minX - r.width * 0.15, y: r.minY + r.height * 0.88))
        p.closeSubpath()
        return p
    }
}
