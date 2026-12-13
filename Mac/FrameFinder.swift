// Finds the exact video frame (the picture itself, not the viewer panel around it) in a few
// grayscale screen grabs taken while the video plays. Pure code, so it can be tested on its own.
import CoreGraphics
import Foundation

struct FoundFrame {
    var rect: CGRect      // pixels in the grabs, top-left origin
    var aspect: String    // e.g. "16:9"
}

/// Common shapes a project can have. A found frame close to one of these is snapped to it.
let knownAspects: [(String, Double)] = [
    ("16:9", 16 / 9), ("9:16", 9 / 16), ("1:1", 1), ("4:5", 4 / 5), ("5:4", 5 / 4),
    ("4:3", 4 / 3), ("3:4", 3 / 4), ("2:3", 2 / 3), ("3:2", 3 / 2),
    ("1.85:1", 1.85), ("2.39:1", 2.39), ("21:9", 21 / 9)
]

/// aspect: the timeline's exact shape (width / height) when the editor told us, else nil.
func findFrame(frames: [[UInt8]], width: Int, height: Int, aspect: (String, Double)? = nil) -> FoundFrame? {
    guard frames.count >= 3, width > 32, height > 32 else { return nil }

    // 1. Rough area: the biggest block of 8x8 cells that changed while playing.
    let cell = 8, cols = width / cell, rows = height / cell
    var hits = [Int](repeating: 0, count: cols * rows)
    for f in 1..<frames.count {
        let a = frames[f - 1], b = frames[f]
        for r in 0..<rows {
            for c in 0..<cols {
                var sum = 0
                for y in 0..<cell {
                    let row = (r * cell + y) * width + c * cell
                    for x in 0..<cell { sum += abs(Int(a[row + x]) - Int(b[row + x])) }
                }
                if sum > 2 * cell * cell { hits[r * cols + c] += 1 }
            }
        }
    }
    var mask = hits.map { $0 >= 1 }
    mask = morph(mask, cols, rows, 2, grow: true)
    mask = morph(mask, cols, rows, 2, grow: false)
    guard let (c0, r0, c1, r1, count) = biggestBlock(mask, cols, rows),
          count > cols * rows / 80, c1 - c0 >= 5, r1 - r0 >= 5 else { return nil }
    var left = c0 * cell, top = r0 * cell, right = (c1 + 1) * cell, bottom = (r1 + 1) * cell

    // 2. Exact edges: the picture's border is a long straight line with a sharp step in brightness.
    let last = frames[frames.count - 1]
    let px = { (x: Int, y: Int) -> Int in Int(last[min(height - 1, max(0, y)) * width + min(width - 1, max(0, x))]) }
    let reach = cell * 3
    let midRows = (top + (bottom - top) / 6)..<(bottom - (bottom - top) / 6)
    let midCols = (left + (right - left) / 6)..<(right - (right - left) / 6)
    func strongest(_ range: ClosedRange<Int>, _ strength: (Int) -> Int) -> Int? {
        let values = range.map { ($0, strength($0)) }
        let sorted = values.map(\.1).sorted()
        guard let best = values.max(by: { $0.1 < $1.1 }), sorted.count > 4 else { return nil }
        let median = max(1, sorted[sorted.count / 2])
        return best.1 > median * 4 && best.1 > midRows.count * 3 ? best.0 : nil
    }
    let vEdge = { (x: Int) in midRows.reduce(0) { $0 + abs(px(x, $1) - px(x - 1, $1)) } }
    let hEdge = { (y: Int) in midCols.reduce(0) { $0 + abs(px($1, y) - px($1, y - 1)) } }
    let l = strongest(max(1, left - reach)...min(width - 1, left + reach), vEdge)
    let r = strongest(max(1, right - reach)...min(width - 1, right + reach), vEdge)
    let t = strongest(max(1, top - reach)...min(height - 1, top + reach), hEdge)
    let b = strongest(max(1, bottom - reach)...min(height - 1, bottom + reach), hEdge)
    if let l { left = l }
    if let r { right = r }
    if let t { top = t }
    if let b { bottom = b }
    guard right - left > 20, bottom - top > 20 else { return nil }

    // 3. Use the project's shape. If one pair of edges is certain, try each common shape for the
    //    other pair and keep the one whose edges really are there (a still, dark part of the
    //    picture doesn't move, so the moving area alone can be too small).
    let widthSure = l != nil && r != nil, heightSure = t != nil && b != nil
    let motionW = right - left, motionH = bottom - top
    let hMin = max(1, midCols.count * 3), vMin = max(1, midRows.count * 3)
    func at(_ v: Int, _ limit: Int, _ edge: (Int) -> Int) -> Int {
        (max(1, v - 1)...min(limit - 1, max(1, v + 1))).map(edge).max() ?? 0
    }
    // Every candidate must contain the moving area and have a real border on all four sides;
    // the biggest one wins, because a still part of the picture can only make the moving area smaller.
    // The viewer's empty background, measured just outside the moving area.
    func median(_ v: [Int]) -> Int { v.isEmpty ? -999 : v.sorted()[v.count / 2] }
    let bgSide = median(midRows.flatMap { [px(left - 4, $0), px(right + 4, $0)] })
    let bgEnds = median(midCols.flatMap { [px($0, top - 4), px($0, bottom + 4)] })
    // True when most of a strip looks like that empty background, i.e. it is not part of the picture.
    func isBackground(rows: Range<Int>, cols: Range<Int>, _ bg: Int) -> Bool {
        guard !rows.isEmpty, !cols.isEmpty else { return false }
        var same = 0, all = 0
        for y in stride(from: rows.lowerBound, to: rows.upperBound, by: 2) {
            for x in stride(from: cols.lowerBound, to: cols.upperBound, by: 4) {
                all += 1
                if abs(px(x, y) - bg) <= 3 { same += 1 }
            }
        }
        return all > 0 && same * 2 > all
    }
    var best: (area: Int, rect: CGRect, name: String)?
    func consider(_ rect: CGRect, _ name: String) {
        let area = Int(rect.width * rect.height)
        if area > (best?.area ?? 0) { best = (area, rect, name) }
    }
    let shapes = aspect.map { [$0] } ?? knownAspects
    for (name, ratio) in shapes {
        if widthSure {
            let h = Int((Double(motionW) / ratio).rounded())
            if h >= motionH - 4, h < height - 2 {
                for y in stride(from: max(1, bottom - h - 2), through: min(top + 2, height - h - 1), by: 1)
                where at(y, height, hEdge) >= hMin && at(y + h, height, hEdge) >= hMin
                    && !isBackground(rows: (y + 2)..<max(y + 2, top - 1), cols: midCols, bgSide)
                    && !isBackground(rows: (bottom + 1)..<max(bottom + 1, y + h - 2), cols: midCols, bgSide) {
                    consider(CGRect(x: left, y: y, width: motionW, height: h), name)
                }
            }
        }
        if heightSure {
            let w = Int((Double(motionH) * ratio).rounded())
            if w >= motionW - 4, w < width - 2 {
                for x in stride(from: max(1, right - w - 2), through: min(left + 2, width - w - 1), by: 1)
                where at(x, width, vEdge) >= vMin && at(x + w, width, vEdge) >= vMin
                    && !isBackground(rows: midRows, cols: (x + 2)..<max(x + 2, left - 1), bgEnds)
                    && !isBackground(rows: midRows, cols: (right + 1)..<max(right + 1, x + w - 2), bgEnds) {
                    consider(CGRect(x: x, y: top, width: w, height: motionH), name)
                }
            }
        }
    }
    if let best { return FoundFrame(rect: best.rect, aspect: best.name) }
    // Known shape but no clear border (e.g. a very dark shot): fit that shape to the side we're sure of.
    if let (name, ratio) = aspect {
        var rect = CGRect(x: left, y: top, width: motionW, height: motionH)
        let wider = Double(motionW) / Double(motionH) >= ratio
        if widthSure || (!heightSure && wider) {
            // Width is right; part of the height was still, so take the height from the shape.
            let h = CGFloat(Double(motionW) / ratio)
            let y = t.map { CGFloat($0) } ?? b.map { CGFloat($0) - h } ?? CGFloat(top + motionH / 2) - h / 2
            rect = CGRect(x: rect.minX, y: y, width: rect.width, height: h)
        } else {
            let w = CGFloat(Double(motionH) * ratio)
            rect = CGRect(x: CGFloat(left + motionW / 2) - w / 2, y: rect.minY, width: w, height: rect.height)
        }
        return FoundFrame(rect: rect, aspect: name)
    }
    let rect = CGRect(x: left, y: top, width: motionW, height: motionH)
    let ratio = Double(motionW) / Double(motionH)
    if let near = knownAspects.first(where: { abs($0.1 / ratio - 1) < 0.03 }) {
        return FoundFrame(rect: rect, aspect: near.0)
    }
    return FoundFrame(rect: rect, aspect: String(format: "%.2f:1", ratio))
}

private func morph(_ mask: [Bool], _ cols: Int, _ rows: Int, _ n: Int, grow: Bool) -> [Bool] {
    var out = mask
    for r in 0..<rows {
        for c in 0..<cols {
            var any = false, all = true
            for dr in -n...n {
                for dc in -n...n {
                    let nr = r + dr, nc = c + dc
                    let v = nr >= 0 && nr < rows && nc >= 0 && nc < cols ? mask[nr * cols + nc] : false
                    any = any || v
                    all = all && v
                }
            }
            out[r * cols + c] = grow ? any : all
        }
    }
    return out
}

private func biggestBlock(_ mask: [Bool], _ cols: Int, _ rows: Int) -> (Int, Int, Int, Int, Int)? {
    var seen = [Bool](repeating: false, count: mask.count)
    var best: (Int, Int, Int, Int, Int)?
    for start in mask.indices where mask[start] && !seen[start] {
        var stack = [start], count = 0
        var minC = cols, minR = rows, maxC = 0, maxR = 0
        seen[start] = true
        while let i = stack.popLast() {
            count += 1
            let r = i / cols, c = i % cols
            minC = min(minC, c); maxC = max(maxC, c); minR = min(minR, r); maxR = max(maxR, r)
            for (dr, dc) in [(0, 1), (0, -1), (1, 0), (-1, 0)] {
                let nr = r + dr, nc = c + dc
                guard nr >= 0, nr < rows, nc >= 0, nc < cols else { continue }
                let j = nr * cols + nc
                if mask[j] && !seen[j] { seen[j] = true; stack.append(j) }
            }
        }
        if count > (best?.4 ?? 0) { best = (minC, minR, maxC, maxR, count) }
    }
    return best
}

// MARK: - Finding the frame without playback, when the editor tells us its exact shape

/// Looks in one grayscale grab for the biggest rectangle of exactly `aspect` (width / height) whose
/// four borders are continuous: the brightness steps along (almost) their whole length, while just
/// outside them it is plain. Works while paused. `mustContain` is where something moved, if known.
func findFrameStill(_ pixels: [UInt8], width: Int, height: Int, aspect: Double,
                    minWidth: Int? = nil, mustContain: CGRect? = nil) -> (rect: CGRect, strength: Double)? {
    guard width > 40, height > 40, aspect > 0 else { return nil }
    let step = 5   // a brightness change this big counts as a border pixel
    let px = { (x: Int, y: Int) -> Int in Int(pixels[y * width + x]) }
    // Running counts: border pixels down each column / along each row, and "busy" pixels the other way.
    var vOn = [Int32](repeating: 0, count: (height + 1) * width)
    var hOn = [Int32](repeating: 0, count: (width + 1) * height)
    var vBusy = [Int32](repeating: 0, count: (height + 1) * width)
    var hBusy = [Int32](repeating: 0, count: (width + 1) * height)
    for y in 0..<height {
        for x in 0..<width {
            let gx = x > 0 && x < width - 1 ? abs(px(x + 1, y) - px(x - 1, y)) : 0
            let gy = y > 0 && y < height - 1 ? abs(px(x, y + 1) - px(x, y - 1)) : 0
            vOn[(y + 1) * width + x] = vOn[y * width + x] + (gx >= step ? 1 : 0)
            hOn[y * (width + 1) + x + 1] = hOn[y * (width + 1) + x] + (gy >= step ? 1 : 0)
            vBusy[(y + 1) * width + x] = vBusy[y * width + x] + (gy >= step ? 1 : 0)
            hBusy[y * (width + 1) + x + 1] = hBusy[y * (width + 1) + x] + (gx >= step ? 1 : 0)
        }
    }
    func column(_ a: [Int32], _ x: Int, _ y0: Int, _ y1: Int) -> Double {
        guard x >= 0, x < width else { return 0 }
        return Double(a[y1 * width + x] - a[y0 * width + x]) / Double(max(1, y1 - y0))
    }
    func row(_ a: [Int32], _ y: Int, _ x0: Int, _ x1: Int) -> Double {
        guard y >= 0, y < height else { return 0 }
        return Double(a[y * (width + 1) + x1] - a[y * (width + 1) + x0]) / Double(max(1, x1 - x0))
    }
    /// 0...1: the weakest side's share of border pixels, minus how busy it is just outside.
    func score(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Double {
        // The picture never sits right on the window's own edge (that's the window, not the video).
        guard x >= 6, y >= 6, x + w < width - 6, y + h < height - 6 else { return 0 }
        let gap = 3
        let l = (-1...1).map { column(vOn, x + $0, y, y + h) }.max()! - column(vBusy, x - gap, y, y + h)
        let r = (-1...1).map { column(vOn, x + w + $0, y, y + h) }.max()! - column(vBusy, x + w + gap, y, y + h)
        let t = (-1...1).map { row(hOn, y + $0, x, x + w) }.max()! - row(hBusy, y - gap, x, x + w)
        let b = (-1...1).map { row(hOn, y + h + $0, x, x + w) }.max()! - row(hBusy, y + h + gap, x, x + w)
        return min(l, r, t, b)
    }
    var found: [(x: Int, y: Int, w: Int, s: Double)] = []
    let smallest = minWidth ?? width / 4
    for w in stride(from: smallest, through: width - 12, by: 2) {
        let h = Int((Double(w) / aspect).rounded())
        guard h > 20, h < height - 12 else { continue }
        var top: (x: Int, y: Int, w: Int, s: Double) = (0, 0, w, 0)
        for y in stride(from: 6, to: height - h - 6, by: 2) {
            for x in stride(from: 6, to: width - w - 6, by: 2) {
                if let m = mustContain, !CGRect(x: x, y: y, width: w, height: h).insetBy(dx: -4, dy: -4).contains(m) { continue }
                let s = score(x, y, w, h)
                if s > top.s { top = (x, y, w, s) }
            }
        }
        if top.s >= 0.6 { found.append(top) }
    }
    // Several sizes can pass (thumbnails too): the picture in the viewer is the biggest.
    guard let best = found.max(by: { $0.w < $1.w }) else { return nil }
    var fine = best
    for w in (best.w - 2)...(best.w + 2) where w > 20 {
        let h = Int((Double(w) / aspect).rounded())
        for y in (best.y - 2)...(best.y + 2) {
            for x in (best.x - 2)...(best.x + 2) {
                let s = score(x, y, w, h)
                if s > fine.s { fine = (x, y, w, s) }
            }
        }
    }
    let h = (Double(fine.w) / aspect).rounded()
    return (CGRect(x: fine.x, y: fine.y, width: fine.w, height: Int(h)), fine.s)
}

// MARK: - Finding a frame of known shape sitting on a plain viewer background (After Effects, Premiere Pro)

/// Quick check that a frame found earlier is still there: plain viewer background just outside `rect`, picture just inside.
/// Looks only at the edges, so it costs almost nothing and can run every second during playback.
func framePlainHolds(_ pixels: [UInt8], width: Int, height: Int, rect: CGRect) -> Bool {
    let x0 = Int(rect.minX.rounded()), y0 = Int(rect.minY.rounded()), w = Int(rect.width.rounded()), h = Int(rect.height.rounded())
    guard w > 12, h > 12, x0 >= 6, y0 >= 6, x0 + w <= width - 6, y0 + h <= height - 6 else { return false }
    func px(_ x: Int, _ y: Int) -> Int { Int(pixels[y * width + x]) }
    // Background level: the most common grey in the band around the frame.
    var ring: [Int] = []
    for d in 3...5 {
        for x in Swift.stride(from: x0, to: x0 + w, by: 2) { ring.append(px(x, y0 - d)); ring.append(px(x, y0 + h - 1 + d)) }
        for y in Swift.stride(from: y0, to: y0 + h, by: 2) { ring.append(px(x0 - d, y)); ring.append(px(x0 + w - 1 + d, y)) }
    }
    var histogram = [Int](repeating: 0, count: 256)
    for v in ring { histogram[v] += 1 }
    let level = histogram.indices.max(by: { histogram[$0] < histogram[$1] }) ?? 0
    let outside = Double(ring.filter { abs($0 - level) <= 3 }.count) / Double(ring.count)
    // Just inside the edge should be picture, not background.
    var edge: [Int] = []
    for d in 1...2 {
        for x in Swift.stride(from: x0 + 2, to: x0 + w - 2, by: 2) { edge.append(px(x, y0 + d)); edge.append(px(x, y0 + h - 1 - d)) }
        for y in Swift.stride(from: y0 + 2, to: y0 + h - 2, by: 2) { edge.append(px(x0 + d, y)); edge.append(px(x0 + w - 1 - d, y)) }
    }
    let inside = Double(edge.filter { abs($0 - level) <= 2 }.count) / Double(max(1, edge.count))
    return outside > 0.9 && inside < 0.7
}

/// The biggest rectangle of exactly `aspect` (width / height) whose surrounding band is one plain colour
/// (the viewer's background) while its own edge is not. Works on a single grab, playing or paused.
func findFramePlain(_ pixels: [UInt8], width: Int, height: Int, aspect: Double,
                    near: CGRect? = nil) -> (rect: CGRect, strength: Double)? {
    guard width > 60, height > 60, aspect > 0 else { return nil }
    // The most common grey levels are the candidates for the viewer background.
    var histogram = [Int](repeating: 0, count: 256)
    for p in pixels { histogram[Int(p)] += 1 }
    let levels = (0..<256).sorted { histogram[$0] > histogram[$1] }.prefix(3).filter { $0 > 3 && $0 < 250 }
    var best: (rect: CGRect, strength: Double)?

    for level in levels {
        // Integral image of "looks like background" pixels.
        let stride = width + 1
        var sum = [Int32](repeating: 0, count: stride * (height + 1))
        for y in 0..<height {
            var row: Int32 = 0
            for x in 0..<width {
                if abs(Int(pixels[y * width + x]) - level) <= 2 { row += 1 }
                sum[(y + 1) * stride + x + 1] = sum[y * stride + x + 1] + row
            }
        }
        func share(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Double {
            let a = max(0, min(width, x0)), b = max(0, min(height, y0)), c = max(0, min(width, x1)), d = max(0, min(height, y1))
            guard c > a, d > b else { return 0 }
            let total = sum[d * stride + c] - sum[b * stride + c] - sum[d * stride + a] + sum[b * stride + a]
            return Double(total) / Double((c - a) * (d - b))
        }
        func score(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> (outside: Double, inside: Double) {
            let g = 2, t = 3   // gap, then a 3 px band
            let outside = min(share(x - g - t, y, x - g, y + h), share(x + w + g, y, x + w + g + t, y + h),
                              share(x, y - g - t, x + w, y - g), share(x, y + h + g, x + w, y + h + g + t))
            let inside = max(share(x + 1, y + 2, x + 3, y + h - 2), share(x + w - 3, y + 2, x + w - 1, y + h - 2),
                             share(x + 2, y + 1, x + w - 2, y + 3), share(x + 2, y + h - 3, x + w - 2, y + h - 1))
            return (outside, inside)
        }
        // Coarse search, biggest first; the first convincing hit at each width is kept.
        var hit: (x: Int, y: Int, w: Int)?
        let maxW = min(width - 12, Int(Double(height - 12) * aspect))
        outer: for w in Swift.stride(from: maxW, through: max(24, width / 10), by: -2) {
            let h = Int((Double(w) / aspect).rounded())
            guard h > 20, h < height - 10 else { continue }
            for y in Swift.stride(from: 6, through: height - h - 6, by: 2) {
                for x in Swift.stride(from: 6, through: width - w - 6, by: 2) {
                    if let near, !CGRect(x: x, y: y, width: w, height: h).insetBy(dx: -6, dy: -6).contains(near) { continue }
                    let s = score(x, y, w, h)
                    if s.outside > 0.93, s.inside < 0.6 { hit = (x, y, w); break outer }
                }
            }
        }
        guard let hit else { continue }
        // Refine to the pixel.
        var fine = (x: hit.x, y: hit.y, w: hit.w, s: -1.0)
        for w in (hit.w - 2)...(hit.w + 3) {
            let h = Int((Double(w) / aspect).rounded())
            for y in (hit.y - 3)...(hit.y + 3) {
                for x in (hit.x - 3)...(hit.x + 3) {
                    let s = score(x, y, w, h)
                    guard s.outside > 0.93, s.inside < 0.6 else { continue }
                    let v = s.outside - s.inside + Double(w) * 0.0001
                    if v > fine.s { fine = (x, y, w, v) }
                }
            }
        }
        let h = Int((Double(fine.w) / aspect).rounded())
        let rect = CGRect(x: fine.x, y: fine.y, width: fine.w, height: h)
        if best == nil || rect.width > best!.rect.width { best = (rect, fine.s) }
    }
    return best
}

// Premiere panels, keyframes and the playhead move together. Find the outline of
// the actual picture on its dark surround, even when the timeline is paused.
func premierePicture(_ p: [UInt8], width w: Int, height h: Int) -> CGRect? {
    guard w >= 100, h >= 100, p.count == w*h else { return nil }
    struct Edge { let at: Int; let weight: Int }
    func edges(_ vertical: Bool, _ direction: Int) -> [Int] {
        let length = vertical ? h : w, limit = vertical ? w : h
        let step = vertical ? 1 : w
        var hits: [Edge] = []
        // Sample along each line, but test every possible pixel boundary. The
        // dark gutter may be only two pixels wide at 1x. A ruler line returns
        // to the gutter colour almost immediately, unlike the picture.
        let interval = max(2,length/480)
        for a in 5..<(limit-5) {
            var count = 0
            for b in stride(from: 0, to: length, by: interval) {
                let i = vertical ? b*w+a : a*w+b
                let d = step*direction
                let base = Int(p[i-d])
                if base < 95 && abs(base - Int(p[i-2*d])) <= 7 &&
                    abs(Int(p[i]) - base) > 9 && abs(Int(p[i+2*d]) - base) > 9 {
                    count += 1
                }
            }
            if count >= max(7,length/(interval*20)) { hits.append(Edge(at:a,weight:count)) }
        }
        var selected: [Int] = []
        for e in hits.sorted(by: { $0.weight > $1.weight }) {
            if !selected.contains(where:{ abs($0-e.at)<2 }) { selected.append(e.at) }
            if selected.count == 30 { break }
        }
        return selected
    }
    let left = edges(true,1), right = edges(true,-1)
    let top = edges(false,1), bottom = edges(false,-1)
    var best: CGRect?, bestScore = 0.0
    // All four sides must face the same viewer background. Premiere's panel
    // borders are black dividers against grey controls, sometimes exactly 5:4.
    // Reject flat, dark strips on the inside even when their contrast is high.
    func line(_ i: Int, _ stride: Int, _ step: Int, _ n: Int) -> (score: Double, outside: Double) {
        var hits = 0, flat = 0, count = 0, outside = 0, detail = 0
        for t in Swift.stride(from: 3, to: n-3, by: max(1,n/90)) {
            let j = i+t*stride
            let bg = Int(p[j-step])
            if bg < 95 && abs(bg-Int(p[j-2*step])) < 8 {
                flat += 1
                outside += bg
                let edge = Int(p[j]), inside = Int(p[j+7*step])
                if abs(edge-bg) > 9 && abs(Int(p[j+2*step])-bg) > 9 &&
                    abs(Int(p[j+4*step])-bg) > 6 && abs(inside-bg) > 6 {
                    hits += 1
                    if edge > 42 || abs(edge-inside) > 8 { detail += 1 }
                }
            }
            count += 1
        }
        guard flat*5 >= count*4, detail*6 >= count else { return (0,0) }
        return (Double(hits*3+flat)/Double(count*4), Double(outside)/Double(flat))
    }
    for x in left {
        for r in right where r-x >= max(52,w/10) {
            let dx = r-x+1
            for y in top where y < h*3/4 {
                for b in bottom where b-y > max(40,h/9) {
                    let dy = b-y+1
                    let aspect = Double(dx)/Double(dy)
                    guard aspect >= 0.4, aspect <= 2.75,
                          knownAspects.contains(where:{ abs(Double(dx) - Double(dy)*$0.1) <= max(2.0,2*$0.1) }) else { continue }
                    let (a,above) = line(y*w+x,1,w,dx)
                    guard a > 0.62 else { continue }
                    let (z,below) = line(b*w+x,1,-w,dx)
                    guard z > 0.62 else { continue }
                    let (l,before) = line(y*w+x,w,1,dy)
                    let (rr,after) = line(y*w+r,w,-1,dy)
                    guard min(l,rr) > 0.55, (a+z+l+rr) > 3.0,
                          max(above,below,before,after) - min(above,below,before,after) <= 7 else { continue }
                    // Avoid rectangles made by the divider lines around an empty panel.
                    var lo = 255, hi = 0, changed = 0
                    for yy in stride(from:y+4,to:b-4,by:max(1,dy/26)) {
                        for xx in stride(from:x+4,to:r-4,by:max(1,dx/34)) {
                            let v = Int(p[yy*w+xx])
                            lo = min(lo,v); hi = max(hi,v)
                            if v > 55 { changed += 1 }
                        }
                    }
                    guard hi-lo > 14, changed > 16 else { continue }
                    let score = Double(dx*dy).squareRoot() * (a*z*l*rr) * (1+0.25*Double(x+r)/Double(w))
                    if score > bestScore {
                        bestScore = score
                        best = CGRect(x:x,y:y,width:dx,height:dy)
                    }
                }
            }
        }
    }
    return best
}
