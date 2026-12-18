import AppKit
import CoreGraphics

// Finds pieces of the source image that a traced SVG left out or coloured wrongly, and patches them:
// each gap is cropped from the source, traced on its own (the tracer sees it larger, so it rarely skips it),
// and the result is placed back over the SVG, clipped to the gap so the parts that were right stay as they were.
//
// Coordinates: the tracer pads the source, centred, to a square and the SVG's viewBox covers that square.
// Gaps are kept in that square's 0...1 space, with the origin top-left.

struct GapReport {
    struct Gap { var rect: CGRect; var area: Double; var cells: [Int] }
    var gaps: [Gap]
    /// Share of the subject (the non-background part of the source) that looks missing or wrong.
    var missingFraction: Double
    static let grid = 256

    /// Worth offering a fix: one clear piece, or several smaller ones adding up.
    var looksIncomplete: Bool { (gaps.first?.area ?? 0) >= 0.012 || missingFraction >= 0.03 }
}

enum GapCheck {
    static let N = GapReport.grid

    private static func pixels(_ draw: (CGContext) -> Void) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: N * N * 4)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: N, height: N, bitsPerComponent: 8, bytesPerRow: N * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.interpolationQuality = .high
            draw(ctx)
        }
        return px
    }

    /// Where the padded source sits in the square, in 0...1 units.
    static func contentRect(_ size: CGSize) -> CGRect {
        let side = max(size.width, size.height)
        let w = size.width / side, h = size.height / side
        return CGRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)
    }

    static func check(source: CGImage, svg: String) -> GapReport? {
        guard let art = NSImage(data: Data(svg.utf8)) else { return nil }
        let content = contentRect(CGSize(width: source.width, height: source.height))
        let n = Double(N)
        let src = pixels { ctx in
            ctx.setFillColor(CGColor(gray: 127 / 255, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: N, height: N))
            ctx.draw(source, in: CGRect(x: content.minX * n, y: content.minY * n, width: content.width * n, height: content.height * n))
        }
        let out = pixels { ctx in
            ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: N, height: N))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            art.draw(in: NSRect(x: 0, y: 0, width: N, height: N))
            NSGraphicsContext.restoreGraphicsState()
        }
        let x0 = Int((content.minX * n).rounded(.up)) + 1, x1 = Int((content.maxX * n).rounded(.down)) - 2
        let y0 = Int((content.minY * n).rounded(.up)) + 1, y1 = Int((content.maxY * n).rounded(.down)) - 2
        guard x1 > x0 + 4, y1 > y0 + 4 else { return nil }

        func blur(_ c: [Float]) -> [Float] {
            var o = c
            for y in 1..<N-1 { for x in 1..<N-1 {
                var s: Float = 0
                for dy in -1...1 { for dx in -1...1 { s += c[(y+dy)*N + x+dx] } }
                o[y*N+x] = s / 9 } }
            return o
        }
        func chan(_ p: [UInt8], _ k: Int) -> [Float] { blur((0..<N*N).map { Float(p[$0*4+k]) }) }
        let sR = chan(src, 0), sG = chan(src, 1), sB = chan(src, 2)
        let oR = chan(out, 0), oG = chan(out, 1), oB = chan(out, 2)

        // Background: the most common (quantised) colour along the content's edge.
        var counts: [Int: Int] = [:]
        func vote(_ i: Int) { counts[(Int(sR[i]) / 24) << 10 | (Int(sG[i]) / 24) << 5 | Int(sB[i]) / 24, default: 0] += 1 }
        for x in x0...x1 { vote(y0*N+x); vote(y1*N+x) }
        for y in y0...y1 { vote(y*N+x0); vote(y*N+x1) }
        let key = counts.max { $0.value < $1.value }?.key ?? 0
        let bg = (Float((key >> 10) & 31) * 24 + 12, Float((key >> 5) & 31) * 24 + 12, Float(key & 31) * 24 + 12)

        // A subject cell is a gap when no SVG cell within R has a close colour: tolerant of small shifts
        // along outlines, strict about pieces that are absent or drawn in the wrong colour.
        let R = 2
        var mask = [Bool](repeating: false, count: N*N)
        var subjectArea = 0
        for y in y0...y1 { for x in x0...x1 {
            let i = y*N+x
            guard max(abs(sR[i]-bg.0), abs(sG[i]-bg.1), abs(sB[i]-bg.2)) >= 30 else { continue }
            subjectArea += 1
            var best = Float.infinity
            for dy in -R...R { for dx in -R...R {
                // Clamp at the edge: artwork that runs to the border has neighbours outside the grid.
                let j = min(max(y+dy, 0), N-1) * N + min(max(x+dx, 0), N-1)
                best = min(best, max(abs(sR[i]-oR[j]), abs(sG[i]-oG[j]), abs(sB[i]-oB[j])))
            } }
            if best > 48 { mask[i] = true }
        } }
        guard subjectArea > 0 else { return GapReport(gaps: [], missingFraction: 0) }
        // Join nearby bits of one piece.
        var grown = mask
        for y in 1..<N-1 { for x in 1..<N-1 where !mask[y*N+x] {
            if mask[y*N+x-1] || mask[y*N+x+1] || mask[(y-1)*N+x] || mask[(y+1)*N+x] { grown[y*N+x] = true } } }

        var seen = [Bool](repeating: false, count: N*N)
        var gaps: [GapReport.Gap] = []
        var missing = 0
        let minArea = max(10, subjectArea / 250)
        for start in 0..<N*N where grown[start] && !seen[start] {
            var stack = [start], cells: [Int] = []
            seen[start] = true
            var mnx = N, mny = N, mxx = 0, mxy = 0
            while let i = stack.popLast() {
                cells.append(i)
                let x = i % N, y = i / N
                mnx = min(mnx, x); mxx = max(mxx, x); mny = min(mny, y); mxy = max(mxy, y)
                for j in [i-1, i+1, i-N, i+N] where j >= 0 && j < N*N && grown[j] && !seen[j] { seen[j] = true; stack.append(j) }
            }
            guard cells.count >= minArea else { continue }
            missing += cells.count
            // Bitmap rows run top-down, so these are top-left-origin square coordinates already.
            gaps.append(.init(rect: CGRect(x: Double(mnx) / n, y: Double(mny) / n,
                                           width: Double(mxx - mnx + 1) / n, height: Double(mxy - mny + 1) / n),
                              area: Double(cells.count) / Double(subjectArea), cells: cells))
        }
        gaps.sort { $0.area > $1.area }
        return GapReport(gaps: gaps, missingFraction: Double(missing) / Double(subjectArea))
    }
}

/// One area to retrace: a square crop around one or more nearby gaps.
struct PatchRegion: Codable {
    var crop: CGRect       // in square 0...1 coordinates, inside the content
    var cells: [Int]       // gap cells to clip the patch to
}

enum Patcher {
    static let maxRegions = 3

    /// Groups gaps into at most `maxRegions` square crops with some context around each.
    static func regions(for report: GapReport, sourceSize: CGSize) -> [PatchRegion] {
        let content = GapCheck.contentRect(sourceSize)
        func cropAround(_ r: CGRect) -> CGRect {
            let side = min(max(max(r.width, r.height) * 1.7, 0.16), min(content.width, content.height))
            var c = CGRect(x: r.midX - side / 2, y: r.midY - side / 2, width: side, height: side)
            c.origin.x = min(max(c.minX, content.minX), content.maxX - side)
            c.origin.y = min(max(c.minY, content.minY), content.maxY - side)
            return c
        }
        var out: [PatchRegion] = []
        for gap in report.gaps {
            let crop = cropAround(gap.rect)
            // Fold into an existing region when this gap already sits well inside it.
            if let i = out.firstIndex(where: { $0.crop.insetBy(dx: $0.crop.width * 0.08, dy: $0.crop.height * 0.08).contains(gap.rect) }) {
                out[i].cells += gap.cells
                continue
            }
            guard out.count < maxRegions else { break }
            out.append(PatchRegion(crop: crop, cells: gap.cells))
        }
        return out
    }

    /// The crop as a PNG at the source's own resolution.
    static func cropImage(_ source: CGImage, _ region: PatchRegion) -> Data? {
        let w = Double(source.width), h = Double(source.height), side = max(w, h)
        let ox = (side - w) / 2, oy = (side - h) / 2
        let rect = CGRect(x: region.crop.minX * side - ox, y: region.crop.minY * side - oy,
                          width: region.crop.width * side, height: region.crop.height * side).integral
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard rect.width >= 8, rect.height >= 8, let cut = source.cropping(to: rect) else { return nil }
        return NSBitmapImageRep(cgImage: cut).representation(using: .png, properties: [:])
    }

    static func viewBox(_ svg: String) -> CGRect? {
        guard let r = svg.range(of: #"viewBox\s*=\s*"[^"]*""#, options: .regularExpression) else { return nil }
        let nums = svg[r].split(whereSeparator: { !"0123456789.-".contains($0) }).compactMap { Double($0) }
        return nums.count == 4 && nums[2] > 0 && nums[3] > 0 ? CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3]) : nil
    }

    /// Places a traced crop over the SVG, clipped to its gap cells.
    static func merge(svg: String, patch: String, region: PatchRegion, index: Int) -> String? {
        guard let main = viewBox(svg), let pv = viewBox(patch),
              let open = patch.range(of: #"<svg\b[^>]*>"#, options: .regularExpression),
              let close = patch.range(of: "</svg>", options: .backwards),
              let end = svg.range(of: "</svg>", options: .backwards) else { return nil }
        var body = String(patch[open.upperBound..<close.lowerBound])
        // The patch's own background would paint over the whole crop: drop it.
        if let bgRange = body.range(of: #"<g id="background">[\s\S]*?</g>"#, options: .regularExpression) { body.removeSubrange(bgRange) }
        // Keep its gradients and clip ids from clashing with the main SVG's.
        let prefix = "tw-fix\(index)-"
        body = body.replacingOccurrences(of: #"id="([^"]+)""#, with: "id=\"\(prefix)$1\"", options: .regularExpression)
        body = body.replacingOccurrences(of: #"url\(#([^)]+)\)"#, with: "url(#\(prefix)$1)", options: .regularExpression)
        body = body.replacingOccurrences(of: ##"href="#([^"]+)""##, with: "href=\"#\(prefix)$1\"", options: .regularExpression)

        // The patch's viewBox covers the crop (the tracer pads non-square crops to a square, centred).
        let crop = region.crop
        let k = max(crop.width, crop.height) / max(pv.width, pv.height)
        let padX = (max(crop.width, crop.height) - crop.width) / 2, padY = (max(crop.width, crop.height) - crop.height) / 2
        let sx = main.width, sy = main.height
        let tx = main.minX + (crop.minX - padX) * sx - pv.minX * k * sx
        let ty = main.minY + (crop.minY - padY) * sy - pv.minY * k * sy
        func f(_ v: Double) -> String { String(format: "%.2f", v) }

        // Mask: the gap cells grown by three cells, as row runs of rectangles in the main viewBox,
        // blurred so the patch fades into the drawing instead of ending in stair-steps.
        let N = GapReport.grid
        var cell = Set(region.cells)
        for _ in 0..<3 {
            var next = cell
            for i in cell { for j in [i-1, i+1, i-N, i+N] where j >= 0 && j < N*N { next.insert(j) } }
            cell = next
        }
        var rects: [String] = []
        let cw = sx / Double(N), ch = sy / Double(N)
        for y in 0..<N {
            var x = 0
            while x < N {
                guard cell.contains(y*N+x) else { x += 1; continue }
                let start = x
                while x < N && cell.contains(y*N+x) { x += 1 }
                rects.append("<rect x=\"\(f(main.minX + Double(start) * cw))\" y=\"\(f(main.minY + Double(y) * ch - 0.3))\" width=\"\(f(Double(x - start) * cw))\" height=\"\(f(ch + 0.6))\"/>")
            }
        }
        let group = """
          <g id="tw-fix\(index)" mask="url(#\(prefix)mask)">
            <filter id="\(prefix)soft" x="-5%" y="-5%" width="110%" height="110%"><feGaussianBlur stdDeviation="\(f(cw * 1.2))"/></filter>
            <mask id="\(prefix)mask" maskUnits="userSpaceOnUse" x="\(f(main.minX))" y="\(f(main.minY))" width="\(f(sx))" height="\(f(sy))"><g fill="#fff" filter="url(#\(prefix)soft)">\(rects.joined())</g></mask>
            <g transform="translate(\(f(tx)) \(f(ty))) scale(\(String(format: "%.5f", k * sx)) \(String(format: "%.5f", k * sy)))">\(body)</g>
          </g>

        """
        var out = svg
        out.insert(contentsOf: group, at: end.lowerBound)
        return out
    }
}
