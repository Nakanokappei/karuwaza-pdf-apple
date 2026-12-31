import Foundation

// From the face of a stamp to ink on paper: how much ink is on it, how hard and where it is pressed,
// and what of that reaches the paper. It follows what happens on paper only as far as it shows; it is
// not a simulation, and none of its values were measured on real stamps.
//
// Units and directions, which the kept files and the sheet share:
// - A place on the face is measured from its middle, x to the right and y up, and half the face's
//   width is 1. A wide face reaches less far than 1 up and down.
// - Ink and pressure are 1 where a stamp is inked and pressed as usual, 0 where not at all.
// - Lengths on paper are in millimeters, so a stamp looks the same at every zoom, and a large one
//   does not get larger blots than a small one.

/// How a stamp is inked and pressed.
struct InkPress: Codable, Equatable, Sendable {
    static let inkAmounts = 0.0...2.0, pressures = 0.0...2.0
    /// The lean can take away all the usual pressure at the edge, not more.
    static let largestLean = 1.0

    /// How much ink is on the face, 1 as usual.
    var inkAmount = 1.0
    /// How hard the middle of the face is pressed, 1 as usual. It is the mean over the face only while the
    /// lean leaves no part of it unpressed.
    var pressure = 1.0
    /// How much harder it is pressed for each half of the face's width to the right (x) and up (y). It
    /// points to where it is pressed harder; zero presses evenly.
    var lean = SIMD2<Double>(0, 0)

    /// How strongly it leans, 0 to 1.
    var leanStrength: Double { min(Self.largestLean, (lean * lean).sum().squareRoot()) }
    /// Where it is pressed harder, in degrees counterclockwise from the right, 0 up to 360.
    var leanDirection: Double {
        let degrees = atan2(lean.y, lean.x) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    /// Leans this strongly, but not more than allowed, toward a direction.
    mutating func setLean(strength: Double, direction: Double) {
        let radians = direction * .pi / 180
        lean = SIMD2(cos(radians), sin(radians)) * min(max(strength, 0), Self.largestLean)
    }

    /// The pressure at a place on the face; never less than none.
    func pressure(at place: SIMD2<Float>) -> Float {
        max(0, Float(pressure) + (SIMD2<Float>(lean) * place).sum())
    }

    /// The same with every value inside its range, as a kept file may say anything.
    var limited: InkPress {
        var limited = self
        limited.inkAmount = min(max(inkAmount, Self.inkAmounts.lowerBound), Self.inkAmounts.upperBound)
        limited.pressure = min(max(pressure, Self.pressures.lowerBound), Self.pressures.upperBound)
        limited.setLean(strength: leanStrength, direction: leanDirection)
        return limited
    }

    /// How a stamp of a texture is usually inked and pressed. Which way it leans is left to chance.
    static func usual(for texture: Seal.Texture, pressing: UInt32) -> InkPress {
        var press = InkPress(), noise = SealNoise(seed: pressing)
        let direction = Double(noise.next()) * 360
        switch texture {
        case .even: break
        case .natural: press.setLean(strength: 0.25, direction: direction)
        case .faint:
            (press.inkAmount, press.pressure) = (0.8, 0.8)
            press.setLean(strength: 0.3, direction: direction)
        }
        return press
    }
}

/// The paper a stamp is pressed on.
struct StampPaper: Codable, Equatable, Sendable {
    static let roughnesses = 0.0...2.0, bleedings = 0.0...2.0

    /// How uneven its surface is: 0 is smooth, 1 as usual. Rough paper is not touched in its hollows, the
    /// less so the harder the stamp is pressed.
    var roughness = 1.0
    /// How far ink creeps along its fibers: 0 is not at all, 1 as usual.
    var bleeding = 1.0

    /// The same with both values inside their ranges, as a kept file may say anything.
    var limited: StampPaper {
        StampPaper(roughness: min(max(roughness, Self.roughnesses.lowerBound), Self.roughnesses.upperBound),
                   bleeding: min(max(bleeding, Self.bleedings.lowerBound), Self.bleedings.upperBound))
    }

    /// The paper of a texture.
    static func usual(for texture: Seal.Texture) -> StampPaper {
        switch texture {
        case .even: StampPaper(roughness: 0, bleeding: 0)
        case .natural: StampPaper()
        case .faint: StampPaper(roughness: 1.1)
        }
    }
}

/// Turns the face of a stamp into ink on paper: thinner where there is less ink or pressure, missing in
/// spots, running out at the edges where there is too much, worn at the edge, and nowhere quite the
/// same color.
struct SealInk {
    let ink: Seal.Ink
    let texture: Seal.Texture
    /// Picks the spots.
    let pressing: UInt32
    let isRound: Bool
    /// The seal's height for a width of 1.
    var aspect: Float = 1
    /// How it is inked and pressed; nil is as usual for the texture.
    var press: InkPress?
    /// The paper it is pressed on; nil is as usual for the texture.
    var paper: StampPaper?
    /// Which way the paper's fibers run, in degrees counterclockwise from the right; nil leaves it to chance.
    var fiberDirection: Double?
    /// The width of the face on paper, in millimeters.
    var width = 18.0

    /// How strongly each thing shows, 0 to 1.
    private struct Strength {
        let wornEdge: Float
        /// How much the color varies.
        let unevenColor: Float
        /// How unevenly the ink lies on the face.
        let unevenInk: Float
    }

    private var strength: Strength {
        switch texture {
        case .even: Strength(wornEdge: 0, unevenColor: 0, unevenInk: 0)
        case .natural: Strength(wornEdge: 0.3, unevenColor: 0.3, unevenInk: 0.25)
        case .faint: Strength(wornEdge: 0.5, unevenColor: 0.35, unevenInk: 0.6)
        }
    }

    /// How dark the ink is for an amount on the paper: at first in proportion, then less and less, as
    /// ink over ink hardly gets darker. An even seal is as dark as its color at the usual amount.
    private func darkness(of amount: Float) -> Float {
        let usual: Float = texture == .even ? 1 - exp(-2) : 1
        return min(1, (1 - exp(-2 * amount)) / usual)
    }

    /// How much of usual paper is not touched at the usual pressure.
    private static let untouched: Float = 0.25
    /// The sizes of what paper is made of, in millimeters: its hollows, its grain and its fibers.
    private static let hollow = 1.5, grain = 0.23, fiberWidth = 0.1

    /// The ink's red, green, blue and alpha at each pixel. `covered` is how much of it the seal covers.
    func press(_ covered: UnsafeBufferPointer<UInt8>, side: Int) -> [UInt8] {
        let color = ink.components, strength = strength
        let press = (press ?? .usual(for: texture, pressing: pressing)).limited
        let paper = (paper ?? .usual(for: texture)).limited
        // An even seal on smooth paper leaves nothing to chance: values in the middle change nothing.
        let isPlain = texture == .even && paper.roughness == 0 && paper.bleeding == 0
        var noise = SealNoise(seed: pressing)
        // The first number is the usual lean's (InkPress.usual).
        _ = noise.next()
        func values(cells: Int, layers: Int) -> [Float] {
            isPlain ? [Float](repeating: 0.5, count: side * side) : noise.layered(side: side, cells: cells, layers: layers)
        }
        // How the ink lies on the face goes with the face; what the paper is like has its own size.
        func cells(of size: Double) -> Int { max(1, min(side, Int((width / size).rounded()))) }
        let broad = values(cells: 3, layers: 3)
        let shade = values(cells: 5, layers: 2)
        let hollows = values(cells: cells(of: Self.hollow), layers: 4)
        let grain = values(cells: cells(of: Self.grain), layers: 2)

        // What reaches the paper, 0 to 1, and how dark it is there.
        let shares = covered.map { Float($0) / 255 }
        let away = Self.distances(to: shares, side: side)
        let largestSpread = Self.largestSpread / Float(width) * Float(side)
        // Twice as rough is not twice as bare.
        let roughness = pow(Float(paper.roughness), 0.7)
        let inkAmount = Float(press.inkAmount), half = Float(side) / 2
        var reached = [Float](repeating: 0, count: side * side), dark = reached
        for y in 0..<side {
            for x in 0..<side {
                let index = y * side + x
                let place = SIMD2((Float(x) + 0.5 - half) / half, (half - Float(y) - 0.5) / half)
                let pressure = press.pressure(at: place)
                let load = inkAmount * (1 + strength.unevenInk * (broad[index] - 0.5))
                let amount = load * pressure
                guard amount > 0 else { continue }
                dark[index] = darkness(of: amount)
                // More than the paper takes is pressed out of the edges, and closes narrow gaps.
                let excess = min(1, max(0, amount - Self.mostTaken) / Self.mostTaken)
                let shape = max(shares[index], min(1, max(0, largestSpread * excess + 0.5 - away[index])) * min(1, excess * 10))
                guard shape > 0 else { continue }
                // Hollows the face did not touch, more of them where it was pressed less.
                let bare = (Self.untouched + 0.35 * (1 - pressure)) * roughness
                let touched = roughness == 0 ? 1 : min(1, max(0, (hollows[index] - bare) / 0.1 + 0.55))
                // The outermost part wears first.
                let distance = isRound ? (place * place).sum().squareRoot() : max(abs(place.x), abs(place.y) / aspect)
                let worn = strength.wornEdge * max(0, (distance - 0.8) / 0.2) * (1 - broad[index])
                // The grain, which little ink does not fill.
                let filled = 1 - Self.untouched * 1.2 * roughness * max(0, 0.55 / max(load, 0.1) - grain[index])
                reached[index] = shape * touched * max(0, 1 - worn) * max(0, filled)
            }
        }
        if paper.bleeding > 0 {
            let direction = (fiberDirection ?? Double(noise.next()) * 360) * .pi / 180
            let fibers = noise.layered(side: side, cells: cells(of: Self.fiberWidth), layers: 1)
            reached = bled(reached, face: shares, dark: dark, bleeding: Float(paper.bleeding), direction: direction, fibers: fibers, side: side)
        }

        var pixels = [UInt8]()
        pixels.reserveCapacity(side * side * 4)
        for index in 0..<side * side {
            let alpha = min(1, max(0, reached[index] * dark[index]))
            // In steps too small to see, so that neighbors are the same and take little room in the file.
            let change = ((shade[index] - 0.5) * 40).rounded() / 40 * strength.unevenColor
            Self.append(color * SIMD3(1 + change * 0.55, 1 + change * 1.15, 1 + change * 1.15) + change * SIMD3(26, 16, 12),
                        alpha: isPlain ? alpha : (alpha * 63).rounded() / 63, to: &pixels)
        }
        return pixels
    }

    // MARK: Bleeding

    /// Ink creeps into the paper, further along its fibers than across them, and further along some fibers
    /// than along others. It softens what was missed inside the face and feathers the edges. `dark` is
    /// how dark the ink is, as more ink creeps further.
    private func bled(_ reached: [Float], face: [Float], dark: [Float], bleeding: Float, direction: Double,
                      fibers: [Float], side: Int) -> [Float] {
        let pixelsPerMm = Double(side) / width
        let along = Self.means(of: reached, direction: direction, reach: 0.16 * Double(bleeding) * pixelsPerMm, side: side)
        let soaked = Self.means(of: along, direction: direction + .pi / 2, reach: 0.05 * Double(bleeding) * pixelsPerMm, side: side)
        // Drawn out along the fibers, the spots of the noise become fibers.
        let streaks = Self.means(of: fibers, direction: direction, reach: 0.5 * pixelsPerMm, side: side)
        return reached.indices.map { index in
            let ink = soaked[index]
            guard ink > 0 else { return reached[index] }
            let level = 0.5 - bleeding * dark[index] * (0.12 + (streaks[index] - 0.5) * 1.6)
            let creeps = min(1, max(0, (ink - level) / 0.32 + 0.5))
            // Inside the face it evens out; beyond the edge it is the ink of the edge that creeps on.
            let strength = ink.squareRoot() + (ink - ink.squareRoot()) * face[index]
            return max(reached[index], creeps * strength)
        }
    }

    /// The means of the values up to `reach` pixels away, to both sides along a direction; those beyond the
    /// picture count as 0.
    private static func means(of values: [Float], direction: Double, reach: Double, side: Int) -> [Float] {
        // Up to about 17 places are enough to tell a line; y runs down in the picture.
        let count = min(8, Int(reach.rounded(.up)))
        let steps = (-count...count).map { step in
            let length = reach * Double(step) / Double(max(1, count))
            return (x: Int((cos(direction) * length).rounded()), y: Int((-sin(direction) * length).rounded()))
        }
        let share = 1 / Float(steps.count)
        var means = [Float](repeating: 0, count: values.count)
        values.withUnsafeBufferPointer { values in
            means.withUnsafeMutableBufferPointer { means in
                for step in steps {
                    for y in max(0, -step.y)..<min(side, side - step.y) {
                        let row = y * side, from = (y + step.y) * side + step.x
                        for x in max(0, -step.x)..<min(side, side - step.x) { means[row + x] += values[from + x] * share }
                    }
                }
            }
        }
        return means
    }

    // MARK: Ink pressed out of the edges

    /// How far ink is pressed out of an edge at most, in millimeters.
    private static let largestSpread: Float = 0.3
    /// The amount of ink from which on some is pressed out; twice as much goes as far as any does.
    private static let mostTaken: Float = 1.4

    /// How far each pixel is from the nearest one the face covers, in pixels; 0 on the face. Passed on from
    /// neighbor to neighbor, down and up again, which is right to within a tenth.
    private static func distances(to shares: [Float], side: Int) -> [Float] {
        var away = shares.map { $0 > 0 ? max(0, 0.5 - $0) : Float(side * 2) }
        let diagonal = Float(2).squareRoot()
        away.withUnsafeMutableBufferPointer { away in
            for y in 0..<side {
                for x in 0..<side {
                    let index = y * side + x
                    var nearest = away[index]
                    if x > 0 { nearest = min(nearest, away[index - 1] + 1) }
                    if y > 0 {
                        nearest = min(nearest, away[index - side] + 1)
                        if x > 0 { nearest = min(nearest, away[index - side - 1] + diagonal) }
                        if x < side - 1 { nearest = min(nearest, away[index - side + 1] + diagonal) }
                    }
                    away[index] = nearest
                }
            }
            for y in (0..<side).reversed() {
                for x in (0..<side).reversed() {
                    let index = y * side + x
                    var nearest = away[index]
                    if x < side - 1 { nearest = min(nearest, away[index + 1] + 1) }
                    if y < side - 1 {
                        nearest = min(nearest, away[index + side] + 1)
                        if x > 0 { nearest = min(nearest, away[index + side - 1] + diagonal) }
                        if x < side - 1 { nearest = min(nearest, away[index + side + 1] + diagonal) }
                    }
                    away[index] = nearest
                }
            }
        }
        return away
    }

    private static func append(_ color: SIMD3<Float>, alpha: Float, to pixels: inout [UInt8]) {
        for channel in 0..<3 { pixels.append(UInt8(min(255, max(0, color[channel])))) }
        pixels.append(UInt8(alpha * 255))
    }

    /// The mean of the values up to `reach` away in a square; those beyond its edge count as 0.
    static func blurred(_ values: [Float], side: Int, reach: Int) -> [Float] {
        // Along one row or column after another, adding the value that comes into reach and taking
        // away the one that leaves it, so that a long reach takes no longer than a short one.
        func blurred(_ values: [Float], step: Int, lineStep: Int) -> [Float] {
            var means = [Float](repeating: 0, count: values.count)
            let share = 1 / Float(reach * 2 + 1)
            values.withUnsafeBufferPointer { values in
                means.withUnsafeMutableBufferPointer { means in
                    for line in 0..<side {
                        let start = line * lineStep
                        var sum: Float = 0
                        for place in 0..<reach { sum += values[start + place * step] }
                        for place in 0..<side {
                            if place + reach < side { sum += values[start + (place + reach) * step] }
                            if place > reach { sum -= values[start + (place - reach - 1) * step] }
                            means[start + place * step] = max(0, sum * share)
                        }
                    }
                }
            }
            return means
        }
        return blurred(blurred(values, step: 1, lineStep: side), step: side, lineStep: 1)
    }
}

/// Smooth random values, the same for the same seed on every device.
struct SealNoise {
    private var state: UInt32

    init(seed: UInt32) { state = seed }

    /// The next random number, from 0 up to 1.
    mutating func next() -> Float {
        state = state &* 1_664_525 &+ 1_013_904_223
        return Float(state >> 8) / Float(1 << 24)
    }

    /// Values from 0 to 1 over a square, changing about `cells` times along its side, with finer
    /// and weaker layers of the same on top.
    mutating func layered(side: Int, cells: Int, layers: Int) -> [Float] {
        var sum = [Float](repeating: 0, count: side * side)
        var cells = cells, strength: Float = 1, total: Float = 0
        for _ in 0..<layers {
            add(side: side, cells: cells, strength: strength, to: &sum)
            total += strength
            strength /= 2
            cells = cells * 21 / 10
        }
        return sum.map { $0 / total }
    }

    /// Random values at the corners of cells, and smoothly in between.
    private mutating func add(side: Int, cells: Int, strength: Float, to sum: inout [Float]) {
        let corners = cells + 1
        let values = (0..<corners * corners).map { _ in next() }
        // The same cell and share along both sides.
        let steps = (0..<side).map { position -> (cell: Int, share: Float) in
            let place = Float(position) / Float(side) * Float(cells), cell = Int(place), t = place - Float(cell)
            return (cell, t * t * (3 - 2 * t))
        }
        for y in 0..<side {
            let row = steps[y].cell * corners, down = steps[y].share
            for x in 0..<side {
                let corner = row + steps[x].cell, share = steps[x].share
                let above = values[corner] + (values[corner + 1] - values[corner]) * share
                let below = values[corner + corners] + (values[corner + corners + 1] - values[corner + corners]) * share
                sum[y * side + x] += (above + (below - above) * down) * strength
            }
        }
    }
}
