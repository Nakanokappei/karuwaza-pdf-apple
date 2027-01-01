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

/// What a texture (質感) stands for: a preset of all that makes up the look of the ink. The ink, the pressure
/// and the paper can then be set by hand for one stamp; the rest stays that of its texture. The values were
/// picked by eye.
struct InkPreset: Sendable {
    /// Its lean has no direction yet, as that is left to chance (InkPress.usual).
    var press = InkPress()
    var paper = StampPaper(roughness: 0, bleeding: 0)
    /// How much the outermost part of the face is worn, 0 to 1.
    var wornEdge: Float = 0
    /// How much the color varies, 0 to 1.
    var unevenColor: Float = 0
    /// How unevenly the ink lies on the face, 0 to 1.
    var unevenInk: Float = 0
    /// Whether the usual amount of ink covers the paper completely.
    var isOpaque = false
    /// Whether nothing but the paper is left to chance.
    var isEven: Bool { wornEdge == 0 && unevenColor == 0 && unevenInk == 0 }

    static func preset(for texture: Seal.Texture) -> InkPreset {
        switch texture {
        case .even:
            InkPreset(isOpaque: true)
        case .natural:
            InkPreset(press: InkPress(lean: SIMD2(0.25, 0), edgeInk: 1), paper: StampPaper(),
                      wornEdge: 0.3, unevenColor: 0.3, unevenInk: 0.25)
        case .faint:
            InkPreset(press: InkPress(inkAmount: 0.8, pressure: 0.8, lean: SIMD2(0.3, 0), edgeInk: 0.6), paper: StampPaper(roughness: 1.1),
                      wornEdge: 0.5, unevenColor: 0.35, unevenInk: 0.6)
        }
    }
}

/// How a stamp is inked and pressed.
struct InkPress: Codable, Equatable, Sendable {
    static let inkAmounts = 0.0...2.0, pressures = 0.0...2.0, edgeInks = 0.0...2.0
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
    /// How much of the ink is pushed from the middle of the lines to their edges, where it gathers: 0 is
    /// none, 1 as usual. It only moves; there is not more of it.
    var edgeInk = 0.0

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
        limited.edgeInk = min(max(edgeInk, Self.edgeInks.lowerBound), Self.edgeInks.upperBound)
        return limited
    }

    /// How a stamp of a texture is usually inked and pressed. Which way it leans is left to chance.
    static func usual(for texture: Seal.Texture, pressing: UInt32) -> InkPress {
        var press = InkPreset.preset(for: texture).press, noise = SealNoise(seed: pressing)
        press.setLean(strength: press.leanStrength, direction: Double(noise.next()) * 360)
        return press
    }
}

extension InkPress {
    /// Reads what a stamp was kept with. One kept before ink gathered at the edges has none there.
    init(from decoder: Decoder) throws {
        let kept = try decoder.container(keyedBy: CodingKeys.self)
        self.init(inkAmount: try kept.decode(Double.self, forKey: .inkAmount), pressure: try kept.decode(Double.self, forKey: .pressure),
                  lean: try kept.decode(SIMD2<Double>.self, forKey: .lean), edgeInk: try kept.decodeIfPresent(Double.self, forKey: .edgeInk) ?? 0)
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
    static func usual(for texture: Seal.Texture) -> StampPaper { InkPreset.preset(for: texture).paper }
}

/// Turns the face of a stamp into ink on paper: thinner where there is less ink or pressure, missing in
/// spots, gathered at the edges and running out of them where there is too much, worn at the edge, and nowhere quite the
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

    /// How dark the ink is for an amount on the paper: at first in proportion, then less and less, as
    /// ink over ink hardly gets darker. Opaque ink is as dark as its color at the usual amount.
    private static func darkness(of amount: Float, isOpaque: Bool) -> Float {
        let usual: Float = isOpaque ? 1 - exp(-2) : 1
        return min(1, (1 - exp(-2 * amount)) / usual)
    }

    /// How much of usual paper is not touched at the usual pressure.
    private static let untouched: Float = 0.25
    /// The sizes of what paper is made of, in millimeters: its hollows, its grain and its fibers.
    private static let hollow = 1.5, grain = 0.23, fiberWidth = 0.1

    /// The ink's red, green, blue and alpha at each pixel. `covered` is how much of it the seal covers.
    func press(_ covered: UnsafeBufferPointer<UInt8>, side: Int) -> [UInt8] {
        let color = ink.components, preset = InkPreset.preset(for: texture)
        let press = (press ?? .usual(for: texture, pressing: pressing)).limited
        let paper = (paper ?? .usual(for: texture)).limited
        // An even seal on smooth paper leaves nothing to chance: values in the middle change nothing.
        let isPlain = preset.isEven && paper.roughness == 0 && paper.bleeding == 0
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

        // How much ink is on the face, and with how much pressure it comes off.
        let inkAmount = Float(press.inkAmount), half = Float(side) / 2
        func place(of index: Int) -> SIMD2<Float> {
            SIMD2((Float(index % side) + 0.5 - half) / half, (half - Float(index / side) - 0.5) / half)
        }
        let loads = broad.map { inkAmount * (1 + preset.unevenInk * ($0 - 0.5)) }
        let amounts = loads.indices.map { loads[$0] * press.pressure(at: place(of: $0)) }

        // What reaches the paper, 0 to 1, and how dark it is there.
        let shares = covered.map { Float($0) / 255 }
        let away = Self.distances(to: shares, side: side)
        let largestSpread = Self.largestSpread / Float(width) * Float(side)
        // Twice as rough is not twice as bare.
        let roughness = pow(Float(paper.roughness), 0.7)
        let gathered = press.edgeInk == 0 ? amounts : Self.gatheredAtEdges(amounts, face: shares, edgeInk: Float(press.edgeInk),
                                                                           pixelsPerMm: Float(side) / Float(width), side: side)
        var reached = [Float](repeating: 0, count: side * side), dark = reached
        for index in 0..<side * side {
            let amount = amounts[index]
            guard amount > 0 else { continue }
            dark[index] = Self.darkness(of: gathered[index], isOpaque: preset.isOpaque)
            // More than the paper takes is pressed out of the edges, and closes narrow gaps.
            let excess = min(1, max(0, amount - Self.mostTaken) / Self.mostTaken)
            let shape = max(shares[index], min(1, max(0, largestSpread * excess + 0.5 - away[index])) * min(1, excess * 10))
            guard shape > 0 else { continue }
            let place = place(of: index), load = loads[index]
            // Hollows the face did not touch, more of them where it was pressed less.
            let bare = (Self.untouched + 0.35 * (1 - press.pressure(at: place))) * roughness
            let touched = roughness == 0 ? 1 : min(1, max(0, (hollows[index] - bare) / 0.1 + 0.55))
            // The outermost part wears first.
            let distance = isRound ? (place * place).sum().squareRoot() : max(abs(place.x), abs(place.y) / aspect)
            let worn = preset.wornEdge * max(0, (distance - 0.8) / 0.2) * (1 - broad[index])
            // The grain, which little ink does not fill.
            let filled = 1 - Self.untouched * 1.2 * roughness * max(0, 0.55 / max(load, 0.1) - grain[index])
            reached[index] = shape * touched * max(0, 1 - worn) * max(0, filled)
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
            let change = ((shade[index] - 0.5) * 40).rounded() / 40 * preset.unevenColor
            Self.append(color * SIMD3(1 + change * 0.55, 1 + change * 1.15, 1 + change * 1.15) + change * SIMD3(26, 16, 12),
                        alpha: isPlain ? alpha : (alpha * 63).rounded() / 63, to: &pixels)
        }
        return pixels
    }

    // MARK: Ink gathered at the edges

    /// How wide the rim of ink inside an edge is, and from how far away the ink in it comes, in millimeters.
    private static let rimWidth: Float = 0.14, rimReach: Float = 1.6

    /// Pressing pushes ink from the middle of the lines to their edges. Each place gives away a share of its
    /// ink, which goes to the rims near it, so the ink on the face stays as much as it was. A place with no
    /// edge near it keeps its own. `internal` for the tests.
    static func gatheredAtEdges(_ amounts: [Float], face: [Float], edgeInk: Float, pixelsPerMm: Float, side: Int) -> [Float] {
        let inside = distances(to: face.map { 1 - $0 }, side: side)
        let rim = inside.map { distance in
            let part = distance / (rimWidth * pixelsPerMm)
            return exp(-part * part)
        }
        let reach = min(side / 4, max(1, Int((rimReach / 2 * pixelsPerMm).rounded())))
        // Twice, so that it comes from all around rather than from a square. What a place gets from another
        // is what that one would get from it, which keeps the sum below the same.
        func spread(_ values: [Float]) -> [Float] { blurred(blurred(values, side: side, reach: reach), side: side, reach: reach) }
        let rimNear = spread(rim.indices.map { rim[$0] * face[$0] })
        // The share given away grows from none where no rim is near.
        let given = rimNear.map { 0.25 * edgeInk * min(1, $0 / 0.2) }
        let coming = spread(amounts.indices.map { rimNear[$0] > 0 ? amounts[$0] * face[$0] * given[$0] / rimNear[$0] : 0 })
        return amounts.indices.map { amounts[$0] * (1 - given[$0]) + rim[$0] * coming[$0] }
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

    /// How far each pixel is from the nearest one with a share above 0, in pixels; 0 on that. Passed on from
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
