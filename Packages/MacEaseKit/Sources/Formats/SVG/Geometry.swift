import Foundation

public struct Point: Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    @inline(__always) static func + (lhs: Point, rhs: Point) -> Point { Point(x: lhs.x + rhs.x, y: lhs.y + rhs.y) }
    @inline(__always) static func - (lhs: Point, rhs: Point) -> Point { Point(x: lhs.x - rhs.x, y: lhs.y - rhs.y) }
    @inline(__always) static func * (lhs: Point, rhs: Double) -> Point { Point(x: lhs.x * rhs, y: lhs.y * rhs) }
    @inline(__always) static prefix func - (point: Point) -> Point { Point(x: -point.x, y: -point.y) }

    @inline(__always) func dot(_ other: Point) -> Double { x * other.x + y * other.y }
    @inline(__always) var length: Double { (x * x + y * y).squareRoot() }

    @inline(__always) var normalized: Point {
        let length = self.length
        return length > 0 ? self * (1 / length) : self
    }

    @inline(__always) func distance(to other: Point) -> Double { (self - other).length }
}

public struct BezierSegment: Hashable, Sendable {
    public var start: Point
    public var control1: Point
    public var control2: Point
    public var end: Point

    @inline(__always)
    func point(at t: Double) -> Point {
        let u = 1 - t
        return start * (u * u * u) + control1 * (3 * u * u * t) + control2 * (3 * u * t * t) + end * (t * t * t)
    }

    @inline(__always)
    func derivative(at t: Double) -> Point {
        let u = 1 - t
        return (control1 - start) * (3 * u * u) + (control2 - control1) * (6 * u * t) + (end - control2) * (3 * t * t)
    }

    @inline(__always)
    func secondDerivative(at t: Double) -> Point {
        (control2 - control1 * 2 + start) * (6 * (1 - t)) + (end - control2 * 2 + control1) * (6 * t)
    }
}

/// Marching squares over a binary mask.
enum Contours {
    static func trace(_ mask: [Bool], width: Int, height: Int) -> [[Point]] {
        trace(mask.map { $0 ? UInt8(1) : 0 }, width: width, height: height)
    }

    /// Closed loops in pixel coordinates.
    static func trace(_ mask: [UInt8], width: Int, height: Int) -> [[Point]] {
        guard width > 0, height > 0 else { return [] }
        let columns = width + 2
        let edgeCount = 2 * (height + 2) * columns
        var next = [Int32](repeating: -1, count: edgeCount)
        var activeEdges: [Int32] = []
        activeEdges.reserveCapacity((width + height) * 4)

        mask.withUnsafeBufferPointer { maskBuf in
            next.withUnsafeMutableBufferPointer { nextBuf in
                guard let m = maskBuf.baseAddress, let nxt = nextBuf.baseAddress else { return }
                @inline(__always) func addEdge(_ from: Int, _ to: Int) {
                    nxt[from] = Int32(to)
                    activeEdges.append(Int32(from))
                }
                for y in -1..<height {
                    let rowTopValid = y >= 0
                    let rowBottomValid = y + 1 < height
                    let topRowBase = y * width
                    let bottomRowBase = (y + 1) * width
                    let rowCellBase = (y + 1) * columns
                    let nextRowCellBase = (y + 2) * columns
                    for x in -1..<width {
                        let tl: Int = (rowTopValid && x >= 0) ? Int(m[topRowBase + x]) : 0
                        let tr: Int = (rowTopValid && x + 1 < width) ? Int(m[topRowBase + x + 1]) : 0
                        let br: Int = (rowBottomValid && x + 1 < width) ? Int(m[bottomRowBase + x + 1]) : 0
                        let bl: Int = (rowBottomValid && x >= 0) ? Int(m[bottomRowBase + x]) : 0
                        let code = (tl << 3) | (tr << 2) | (br << 1) | bl
                        if code == 0 || code == 15 { continue }
                        let col = x + 1
                        let top = 2 * (rowCellBase + col)
                        let left = top + 1
                        let right = 2 * (rowCellBase + col + 1) + 1
                        let bottom = 2 * (nextRowCellBase + col)
                        // Consistent winding: inside on one side.
                        switch code {
                        case 1: addEdge(bottom, left)
                        case 2: addEdge(right, bottom)
                        case 3: addEdge(right, left)
                        case 4: addEdge(top, right)
                        case 5:
                            addEdge(top, left)
                            addEdge(bottom, right)
                        case 6: addEdge(top, bottom)
                        case 7: addEdge(top, left)
                        case 8: addEdge(left, top)
                        case 9: addEdge(bottom, top)
                        case 10:
                            addEdge(left, bottom)
                            addEdge(right, top)
                        case 11: addEdge(right, top)
                        case 12: addEdge(left, right)
                        case 13: addEdge(bottom, right)
                        case 14: addEdge(left, bottom)
                        default: break
                        }
                    }
                }
            }
        }

        activeEdges.sort()
        var loops: [[Point]] = []
        next.withUnsafeMutableBufferPointer { nextBuf in
            guard let nxt = nextBuf.baseAddress else { return }
            for rawStart in activeEdges {
                var edge = Int(rawStart)
                if nxt[edge] < 0 { continue }
                var loop: [Point] = []
                while true {
                    let following = Int(nxt[edge])
                    if following < 0 { break }
                    nxt[edge] = -1
                    let cell = edge >> 1
                    let x = Double(cell % columns - 1)
                    let y = Double(cell / columns - 1)
                    loop.append((edge & 1) == 0 ? Point(x: x + 1, y: y + 0.5) : Point(x: x + 0.5, y: y + 1))
                    edge = following
                }
                if loop.count >= 3 { loops.append(loop) }
            }
        }
        return loops
    }

    static func signedArea(_ loop: [Point]) -> Double {
        let count = loop.count
        guard count > 0 else { return 0 }
        var area = 0.0
        for index in 0..<(count - 1) {
            let current = loop[index]
            let next = loop[index + 1]
            area += current.x * next.y - next.x * current.y
        }
        let last = loop[count - 1]
        let first = loop[0]
        area += last.x * first.y - first.x * last.y
        return area / 2
    }
}

/// Douglas–Peucker on a closed loop.
enum Simplifier {
    static func closedLoop(_ loop: [Point], epsilon: Double) -> [Int] {
        guard loop.count > 3 else { return Array(loop.indices) }
        let origin = loop[0]
        var far = 0
        var maxDistSq = -1.0
        for index in loop.indices {
            let d = loop[index] - origin
            let distSq = d.dot(d)
            if distSq > maxDistSq {
                maxDistSq = distSq
                far = index
            }
        }
        var kept: [Int] = []
        kept.reserveCapacity(loop.count / 2 + 2)
        kept.append(0)
        reduce(loop, start: 0, end: far, epsilon: epsilon, into: &kept)
        if far > 0 {
            let closed = loop + [origin]
            reduce(closed, start: far, end: loop.count, epsilon: epsilon, into: &kept)
            if kept.last == loop.count { kept.removeLast() }
        }
        return kept
    }

    private static func reduce(
        _ points: [Point], start: Int, end: Int, epsilon: Double, into kept: inout [Int]
    ) {
        guard end > start + 1 else {
            if end != kept.last { kept.append(end) }
            return
        }
        let pStart = points[start]
        let pEnd = points[end]
        let dx = pEnd.x - pStart.x
        let dy = pEnd.y - pStart.y
        let length = (dx * dx + dy * dy).squareRoot()
        var farthest = start
        var maxDistance = 0.0
        if length > 0 {
            let threshold = epsilon * length
            let crossBase = dx * pStart.y - dy * pStart.x
            var maxCross = 0.0
            for index in (start + 1)..<end {
                let p = points[index]
                let cross = abs(crossBase + dy * p.x - dx * p.y)
                if cross > maxCross {
                    maxCross = cross
                    farthest = index
                }
            }
            if maxCross <= threshold {
                if end != kept.last { kept.append(end) }
                return
            }
        } else {
            let epsSq = epsilon * epsilon
            for index in (start + 1)..<end {
                let d = points[index] - pStart
                let distSq = d.dot(d)
                if distSq > maxDistance {
                    maxDistance = distSq
                    farthest = index
                }
            }
            if maxDistance <= epsSq {
                if end != kept.last { kept.append(end) }
                return
            }
        }
        reduce(points, start: start, end: farthest, epsilon: epsilon, into: &kept)
        reduce(points, start: farthest, end: end, epsilon: epsilon, into: &kept)
    }
}
