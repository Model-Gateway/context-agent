// Turns stroked shapes into outlines (symbols are filled, never stroked).
// stdin: {name: {stroke, fill, cut: [SVG path data]}}; stdout: {name: path data}.
import CoreGraphics
import Foundation

struct Shape: Decodable { var stroke, fill, cut: [String]? }

let lineWidth: CGFloat = 1.75

/// SVG path data as a CGPath, y down as in the SVG.
func parse(_ data: String) -> CGPath {
    let path = CGMutablePath()
    let text = Array(data.utf8)
    var i = 0
    func skip() { while i < text.count, text[i] == 32 || text[i] == 44 || text[i] == 10 { i += 1 } }
    func isCommand() -> Bool { skip(); return i < text.count && ((65...90).contains(text[i]) || (97...122).contains(text[i])) }
    func number() -> CGFloat {
        skip()
        let start = i
        var dot = false
        if text[i] == 43 || text[i] == 45 { i += 1 }
        while i < text.count {
            let c = text[i]
            if (48...57).contains(c) { i += 1 }
            else if c == 46, !dot { dot = true; i += 1 }
            else if c == 101 { i += 1; if text[i] == 45 { i += 1 } }
            else { break }
        }
        guard let value = Double(String(decoding: text[start..<i], as: UTF8.self)) else { fatalError("bad number in \(data)") }
        return value
    }
    func flag() -> Bool { skip(); defer { i += 1 }; return text[i] == 49 }

    var here = CGPoint.zero, start = CGPoint.zero, handle: CGPoint?
    var command: Character = "M"
    while true {
        skip()
        guard i < text.count else { break }
        if isCommand() { command = Character(UnicodeScalar(text[i])); i += 1 }
        let relative = command.isLowercase
        func point() -> CGPoint {
            let x = number(), y = number()
            return relative ? CGPoint(x: here.x + x, y: here.y + y) : CGPoint(x: x, y: y)
        }
        var nextHandle: CGPoint?
        switch command.uppercased() {
        case "M":
            here = point(); start = here
            path.move(to: here)
            command = relative ? "l" : "L"
        case "L": here = point(); path.addLine(to: here)
        case "H": here.x = number() + (relative ? here.x : 0); path.addLine(to: here)
        case "V": here.y = number() + (relative ? here.y : 0); path.addLine(to: here)
        case "C", "S":
            let first = command.uppercased() == "C" ? point() : handle.map { CGPoint(x: 2 * here.x - $0.x, y: 2 * here.y - $0.y) } ?? here
            let second = point(), end = point()
            path.addCurve(to: end, control1: first, control2: second)
            nextHandle = second
            here = end
        case "Q", "T":
            let control = command.uppercased() == "Q" ? point() : handle.map { CGPoint(x: 2 * here.x - $0.x, y: 2 * here.y - $0.y) } ?? here
            let end = point()
            path.addQuadCurve(to: end, control: control)
            nextHandle = control
            here = end
        case "A":
            let rx = number(), ry = number(), turn = number() * .pi / 180
            let large = flag(), sweep = flag(), end = point()
            arc(path, from: here, to: end, rx: rx, ry: ry, turn: turn, large: large, sweep: sweep)
            here = end
        case "Z": path.closeSubpath(); here = start
        default: fatalError("cannot read \(command) in \(data)")
        }
        handle = nextHandle
    }
    return path
}

/// The SVG specification's endpoint-to-centre conversion (appendix F.6.5).
func arc(_ path: CGMutablePath, from a: CGPoint, to b: CGPoint, rx: CGFloat, ry: CGFloat, turn: CGFloat, large: Bool, sweep: Bool) {
    guard a != b, rx != 0, ry != 0 else { return path.addLine(to: b) }
    var rx = abs(rx), ry = abs(ry)
    let dx = (a.x - b.x) / 2, dy = (a.y - b.y) / 2
    let x = cos(turn) * dx + sin(turn) * dy, y = -sin(turn) * dx + cos(turn) * dy
    let lambda = x * x / (rx * rx) + y * y / (ry * ry)
    if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }
    let over = rx * rx * y * y + ry * ry * x * x
    let factor = (large == sweep ? -1 : 1) * sqrt(max(0, rx * rx * ry * ry - over) / over)
    let cx = factor * rx * y / ry, cy = -factor * ry * x / rx
    let centre = CGPoint(x: cos(turn) * cx - sin(turn) * cy + (a.x + b.x) / 2, y: sin(turn) * cx + cos(turn) * cy + (a.y + b.y) / 2)
    let from = atan2((y - cy) / ry, (x - cx) / rx), to = atan2((-y - cy) / ry, (-x - cx) / rx)
    var delta = to - from
    if sweep, delta < 0 { delta += 2 * .pi }
    if !sweep, delta > 0 { delta -= 2 * .pi }
    let transform = CGAffineTransform(translationX: centre.x, y: centre.y).rotated(by: turn).scaledBy(x: rx, y: ry)
    path.addRelativeArc(center: .zero, radius: 1, startAngle: from, delta: delta, transform: transform)
}

func stroked(_ path: CGPath, _ width: CGFloat = lineWidth) -> CGPath {
    path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
}

func union(_ paths: [CGPath]) -> CGPath {
    paths.reduce(CGPath(rect: .null, transform: nil)) { $0.isEmpty ? $1.normalized() : $0.union($1) }
}

func write(_ path: CGPath) -> String {
    func f(_ p: CGPoint) -> String { String(format: "%.3f %.3f", p.x, p.y) }
    var out = ""
    path.applyWithBlock { element in
        let p = element.pointee.points
        switch element.pointee.type {
        case .moveToPoint: out += "M\(f(p[0]))"
        case .addLineToPoint: out += "L\(f(p[0]))"
        case .addQuadCurveToPoint: out += "Q\(f(p[0])) \(f(p[1]))"
        case .addCurveToPoint: out += "C\(f(p[0])) \(f(p[1])) \(f(p[2]))"
        case .closeSubpath: out += "Z"
        @unknown default: break
        }
    }
    return out
}

let icons = try JSONDecoder().decode([String: Shape].self, from: FileHandle.standardInput.readDataToEndOfFile())
let outlines = icons.mapValues { shape -> String in
    let fills = (shape.fill ?? []).map(parse)
    var result = union((shape.stroke ?? []).map { stroked(parse($0)) } + fills.flatMap { [$0, stroked($0)] })
    for cut in shape.cut ?? [] { result = result.subtracting(stroked(parse(cut))) }
    return write(result)
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
FileHandle.standardOutput.write(try encoder.encode(outlines))
