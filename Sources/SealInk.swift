import Foundation

// From the face of a stamp to ink on paper: how much ink is left on it since it was inked, how hard and where
// it is pressed, and what of that reaches the paper. What makes one stamp look unlike another is mostly what
// it is cut from: the ink on the face gets less with each pressing, and every material loses it in its own way.
//
// The values were fitted by eye and by measuring to one scan of a few real impressions. They make a stamp
// look right; they are not a simulation, and say nothing of other stamps of the same material.
//
// Units and directions, which the kept files and the sheet share:
// - A place on the face is measured from its middle, x to the right and y up, and half the face's
//   width is 1. A wide face reaches less far than 1 up and down.
// - The pressure is 1 where a stamp is pressed as usual, 0 where not at all.
// - Lengths on paper are in millimeters, so a stamp looks the same at every zoom, and a large one
//   does not get larger grains than a small one.

/// How a stamp is pressed.
struct InkPress: Equatable, Sendable {
    static let pressures = 0.0...2.0
    /// The lean can take away all the usual pressure at the edge, not more.
    static let largestLean = 1.0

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
        limited.pressure = min(max(pressure, Self.pressures.lowerBound), Self.pressures.upperBound)
        limited.setLean(strength: leanStrength, direction: leanDirection)
        return limited
    }

    /// How a hand presses that tries to do it the same each time: almost as hard, and almost upright. What it
    /// misses by is left to chance.
    static func usual(pressing: UInt32) -> InkPress {
        var noise = SealNoise(seed: pressing), press = InkPress()
        let direction = Double(noise.next()) * 360
        press.pressure = 0.95 + 0.1 * Double(noise.next())
        press.setLean(strength: 0.04 + 0.1 * Double(noise.next()), direction: direction)
        return press
    }
}

extension InkPress: Codable {
    /// `inkAmount` is not used any more, but an earlier version cannot read a stamp without it.
    private enum CodingKeys: String, CodingKey { case pressure, lean, inkAmount }

    init(from decoder: Decoder) throws {
        let kept = try decoder.container(keyedBy: CodingKeys.self)
        self.init(pressure: try kept.decode(Double.self, forKey: .pressure), lean: try kept.decode(SIMD2<Double>.self, forKey: .lean))
    }

    func encode(to encoder: Encoder) throws {
        var kept = encoder.container(keyedBy: CodingKeys.self)
        try kept.encode(pressure, forKey: .pressure)
        try kept.encode(lean, forKey: .lean)
        try kept.encode(1.0, forKey: .inkAmount)
    }
}

/// How a hard material gives off the ink it was dabbed with, from one pressing to the next.
struct InkTransfer: Sendable {
    /// How much ink is on the face when it was just inked, 1 is enough to cover the paper, and the share of it
    /// still there the next time.
    let ink: Float, kept: Float
    /// How much less is printed in the lowest places of the face, and how large such places are, in millimeters.
    let lowPlaces: Float, lowPlaceSize: Double
    /// The amount of ink at which the lines begin to break up, how large the breaks are, in millimeters, and how
    /// softly they begin: near 0 there is ink or none, near 1 it gets paler.
    let breaks: Float, grainSize: Double, softness: Float
    /// How much of the breaks is the face's own and comes again at the same place; the rest is the paper's.
    let ownGrain: Float
    /// How much more ink stays near the edges of the lines than in their middle.
    let rim: Float
    /// The thin line of ink that stays right along the edges when the middle has given off its own: how much,
    /// and the share of it still there the next time.
    let outline: Float, outlineKept: Float
    /// The share of the face that is tiny pits, which print nothing however much ink there is.
    let pits: Float
    /// The share of the face where a speck of ink stays behind and comes off later.
    let specks: Float
    /// How much harder the frame is pressed, which takes the weight before what is inside it.
    let frame: Float
    /// How far the cut edges are chipped, in millimeters.
    let ragged: Float
    /// How dark the ink gets for its amount.
    let depth: Float

    /// Soft and fine: it prints full at first and then quickly less, until only the outlines and specks are left.
    static let boxwood = InkTransfer(
        ink: 1.18, kept: 0.25, lowPlaces: 0.53, lowPlaceSize: 2.15, breaks: 0.2, grainSize: 0.126, softness: 0.55, ownGrain: 0.22,
        rim: 0.21, outline: 0.55, outlineKept: 0.54, pits: 0, specks: 0.03, frame: 0, ragged: 0.03, depth: 2.6)
    /// Hard, and takes up hardly any ink, so it lasts longer, and its low places are missing each time.
    static let buffaloHorn = InkTransfer(
        ink: 1.34, kept: 0.47, lowPlaces: 0.78, lowPlaceSize: 2.8, breaks: 0.525, grainSize: 0.128, softness: 0.5, ownGrain: 0.7,
        rim: 0.9, outline: 0.67, outlineKept: 0.64, pits: 0, specks: 0.01, frame: 0, ragged: 0.03, depth: 3.5)
    /// Its grain shows from the first pressing on, in lines that are cut less smoothly.
    static let stone = InkTransfer(
        ink: 0.52, kept: 0.52, lowPlaces: 0.14, lowPlaceSize: 1.9, breaks: 0.54, grainSize: 0.082, softness: 0.5, ownGrain: 0.31,
        rim: 0, outline: 0, outlineKept: 0, pits: 0.11, specks: 0.005, frame: 0.5, ragged: 0.08, depth: 1.8)
}

/// Turns the face of a stamp into ink on paper.
struct SealInk {
    let ink: Seal.Ink
    let material: Seal.Material
    /// Which pressing it is since the face was inked, from 1. Rubber holds its own ink and looks the same each time.
    var nthPressing = 1
    let press: InkPress
    /// Picks what is uneven about the face: the same for every pressing of a stamp.
    let faceSeed: UInt32
    /// Picks what this one pressing leaves to chance.
    let pressing: UInt32
    var isRound = false
    /// The width of the face on paper, in millimeters.
    var width = 18.0

    /// The ink's red, green, blue and alpha at each pixel.
    func press(_ face: SealFace) -> [UInt8] {
        let darkness = switch material {
        case .stone: dabbed(face, .stone)
        case .boxwood: dabbed(face, .boxwood)
        case .buffaloHorn: dabbed(face, .buffaloHorn)
        case .rubber: soaked(face)
        }
        let color = (0..<3).map { UInt8(ink.components[$0]) }
        var pixels = [UInt8]()
        pixels.reserveCapacity(darkness.count * 4)
        for dark in darkness {
            pixels.append(contentsOf: color)
            // In steps too small to see, so that neighbors are the same and take little room in the file.
            pixels.append(UInt8((min(1, max(0, dark)) * 63).rounded() / 63 * 255))
        }
        return pixels
    }

    /// How often something of a size in millimeters fits across the face.
    private func cells(of size: Double, side: Int) -> Int { max(1, min(side, Int((width / size).rounded()))) }

    private static func place(of index: Int, side: Int) -> SIMD2<Float> {
        let half = Float(side) / 2
        return SIMD2((Float(index % side) + 0.5 - half) / half, (half - Float(index / side) - 0.5) / half)
    }

    /// How far inside the edge of the nearest line each pixel is, in millimeters; less than 0 beside the lines.
    private func depths(in face: SealFace) -> [Float] {
        let side = face.side, perMm = Float(side) / Float(width), shares = face.covered.map { Float($0) / 255 }
        let outside = Self.distances(to: shares, side: side), inside = Self.distances(to: shares.map { 1 - $0 }, side: side)
        return shares.indices.map { (inside[$0] - outside[$0]) / perMm }
    }

    // MARK: Dabbed with ink

    /// How dark a stamp of a hard material prints, 0 to 1. Its ink lies on the face and gets less each time.
    private func dabbed(_ face: SealFace, _ transfer: InkTransfer) -> [Float] {
        let side = face.side, perMm = Float(side) / Float(width), press = press.limited
        var own = SealNoise(seed: faceSeed), once = SealNoise(seed: pressing)
        let low = Self.spreadEvenly(own.layered(side: side, cells: cells(of: transfer.lowPlaceSize, side: side), layers: 2))
        let grains = cells(of: transfer.grainSize * 1.6, side: side)
        let ownGrain = own.layered(side: side, cells: grains, layers: 2)
        let chips = own.layered(side: side, cells: cells(of: 0.5, side: side), layers: 2)
        let lengths = Self.spreadEvenly(own.layered(side: side, cells: cells(of: 0.9, side: side), layers: 2))
        let paper = once.layered(side: side, cells: grains, layers: 2)
        let grain = Self.spreadEvenly(zip(ownGrain, paper).map { $0 * transfer.ownGrain + $1 * (1 - transfer.ownGrain) })
        let depths = depths(in: face)

        let before = Float(max(1, nthPressing) - 1)
        let left = transfer.ink * pow(transfer.kept, before), leftAlong = transfer.outline * pow(transfer.outlineKept, before)
        let leftInSpecks = before > 0 ? 0.6 * transfer.ink * pow(transfer.kept, before * 0.35) : 0
        return depths.indices.map { index in
            let place = Self.place(of: index, side: side), pressure = press.pressure(at: place), load = left * pressure
            guard pressure > 0 else { return 0 }
            let depth = depths[index] - transfer.ragged * max(0, chips[index] - 0.45) * 4
            // More ink than the paper takes is pressed out of the edges.
            let shape = min(1, max(0, (depth + 0.1 * min(1.5, max(0, load - 0.9))) * perMm + 0.5))
            guard shape > 0 else { return 0 }
            // A thick coat of ink reaches the low places too and closes every gap.
            let coat = min(1, max(0, (load - 1) / 0.25))
            let height = max(0, 1 - transfer.lowPlaces * (1 - 0.85 * coat) * low[index])

            // The ink on the lines: where there is little, it covers less of the paper, and less darkly.
            let fromEdge = Float(Seal.extent) - (isRound ? (place * place).sum().squareRoot() : max(abs(place.x), abs(place.y)))
            let frame = 1 + transfer.frame * (fromEdge < Float(Seal.frameWidth) * 2.3 ? 1 : -0.25)
            let nearEdge = (depth - 0.25) / 0.22, rim = 1 + transfer.rim * (exp(-nearEdge * nearEdge) - 0.4)
            let speck = grain[index] < transfer.specks ? leftInSpecks * pressure : 0
            let amount = max(speck, load * frame * rim * height)
            let covers = 1 - exp(-pow(amount / transfer.breaks, 1.4))
            let touched = min(1, max(0, (covers * (1 + transfer.softness / 2) - grain[index]) / transfer.softness + 0.5)) * min(1, covers * 8)
            let pit = transfer.pits == 0 ? 0 : min(1, max(0, (grain[index] - 1 + transfer.pits) / 0.12 + 0.5))
            let film = (1 - pit) * max(touched, coat) * (1 - exp(-transfer.depth * amount))

            // The line along the edges is a bead of ink rather than a film: it gets thinner and then breaks in
            // lengths, not in grains.
            let bead = leftAlong * pressure * height
            guard bead > 0 else { return shape * film }
            let unbroken = min(1, max(0, (1.25 * (1 - exp(-pow(bead / 0.16, 1.4))) - lengths[index]) / 0.25 + 0.5)) * min(1, bead * 20)
            let fromBead = (depth - 0.15) / (0.06 + 0.06 * min(1, bead))
            return shape * max(film, exp(-fromBead * fromBead) * unbroken * (1 - exp(-transfer.depth * bead)))
        }
    }

    /// The same values spread evenly from 0 to 1, so that the part below 0.1 is a tenth of the area.
    private static func spreadEvenly(_ values: [Float]) -> [Float] {
        let count = Float(values.count), mean = values.reduce(0, +) / count
        let deviation = max((values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / count).squareRoot(), .ulpOfOne)
        return values.map { 1 / (1 + exp(-($0 - mean) / deviation * 1.7)) }
    }

    // MARK: Soaked with ink

    /// How dark usual ink from a soaked stamp is: it goes into the paper and leaves a thin, even film.
    private static let film: Float = 0.35

    /// How dark a rubber stamp prints, 0 to 1: crisp lines without gaps, as its ink comes through the rubber.
    /// The characters of the date are on bands that are turned, and do not stand quite as high as the rest.
    private func soaked(_ face: SealFace) -> [Float] {
        let side = face.side, perMm = Float(side) / Float(width), press = press.limited
        var own = SealNoise(seed: faceSeed), once = SealNoise(seed: pressing)
        let level = own.layered(side: side, cells: cells(of: 4, side: side), layers: 1)
        let paper = once.layered(side: side, cells: cells(of: 0.12, side: side), layers: 2)
        var heights = [Float](repeating: 1, count: side * side)
        let all = CGRect(x: 0, y: 0, width: side, height: side)
        for (position, part) in face.dateCharacters.enumerated() {
            let height = height(of: part.character, at: position), area = part.area.integral.intersection(all)
            guard !area.isEmpty else { continue }
            for y in Int(area.minY)..<Int(area.maxY) { for x in Int(area.minX)..<Int(area.maxX) { heights[y * side + x] = height } }
        }
        let depths = depths(in: face)
        return depths.indices.map { index in
            let pressure = heights[index] * press.pressure(at: Self.place(of: index, side: side))
            // Pressed harder, the soft rubber gets a little wider.
            let shape = min(1, max(0, (depths[index] + 0.09 * (pressure - 1)) * perMm + 0.5))
            guard shape > 0, pressure > 0 else { return 0 }
            return shape * min(1, Self.film * pressure * (1 + 0.3 * (level[index] - 0.5)) * (0.5 + paper[index]))
        }
    }

    /// How high a character of the date stands, 1 being as high as the rest: most are about as high, now and then
    /// one is a little higher and prints darker. It goes with the character and its place, so a date looks the same each time.
    private func height(of character: Character, at position: Int) -> Float {
        let code = character.unicodeScalars.first?.value ?? 0
        var noise = SealNoise(seed: faceSeed &* 31 &+ UInt32(position) &* 1009 &+ code &* 7919)
        // The first number hardly differs for seeds near each other.
        _ = noise.next()
        let chance = noise.next()
        return 0.9 + 0.075 * noise.next() + 0.45 * chance * chance * chance
    }

    // MARK: Distances and means

    /// How far each pixel is from the nearest one with a share above 0, in pixels; 0 on that. Passed on from
    /// neighbor to neighbor, down and up again, which is right to within a tenth.
    static func distances(to shares: [Float], side: Int) -> [Float] {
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
