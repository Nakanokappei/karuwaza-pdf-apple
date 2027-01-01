import SwiftUI

// Setting by hand how a stamp is inked and pressed, and on what paper (InkPress and StampPaper in
// SealInk.swift), in the sheet a stamp is made in. Whoever leaves this alone gets what is usual for the
// texture.

/// The sliders for the ink, the pressure and the paper, and where it is pressed harder.
struct InkPressSettings: View {
    @Binding var seal: Seal

    /// Shows what the texture uses until something is changed; from then on the stamp keeps its own.
    private var press: Binding<InkPress> {
        Binding(get: { seal.usedInkPress }, set: { seal.inkPress = $0 })
    }

    private var paper: Binding<StampPaper> {
        Binding(get: { seal.usedPaper }, set: { seal.paper = $0 })
    }

    var body: some View {
        DisclosureGroup("Ink, Pressure and Paper") {
            VStack(alignment: .leading, spacing: 12) {
                slider("Ink Amount", value: press.inkAmount, in: InkPress.inkAmounts)
                slider("Pressure", value: press.pressure, in: InkPress.pressures)
                HStack(spacing: 16) {
                    LeanControl(press: press)
                        .frame(width: 96, height: 96)
                    VStack(alignment: .leading, spacing: 8) {
                        UnitStepper(title: "Lean: \(percent(press.wrappedValue.leanStrength))", value: leanStrength,
                                    step: 0.05, range: 0...InkPress.largestLean)
                        // Around and around, unlike the lengths a UnitStepper is for.
                        Stepper("Direction: \(degrees)", onIncrement: { turn(by: 1) }, onDecrement: { turn(by: -1) })
                            .disabled(press.wrappedValue.leanStrength == 0)
                    }
                }
                slider("Ink at the Edges", value: press.edgeInk, in: InkPress.edgeInks)
                slider("Paper Roughness", value: paper.roughness, in: StampPaper.roughnesses)
                slider("Bleeding", value: paper.bleeding, in: StampPaper.bleedings)
                Button("Use the Texture’s Settings") { (seal.inkPress, seal.paper) = (nil, nil) }
                    .disabled(seal.inkPress == nil && seal.paper == nil)
            }
            .padding(.top, 8)
        }
    }

    private func slider(_ title: LocalizedStringKey, value: Binding<Double>, in range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).accessibilityHidden(true)
            HStack {
                Slider(value: value, in: range) { Text(title) }
                    .labelsHidden()
                    .accessibilityValue(Text(verbatim: percent(value.wrappedValue)))
                Text(verbatim: percent(value.wrappedValue))
                    .monospacedDigit()
                    .frame(minWidth: 48, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }

    private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    // MARK: Which way it leans

    /// The direction in whole degrees, 0 at the right and 90 at the top.
    private var degrees: String { "\(Int(press.wrappedValue.leanDirection.rounded()) % 360)°" }

    private var leanStrength: Binding<Double> {
        Binding(get: { press.wrappedValue.leanStrength },
                set: { press.wrappedValue.setLean(strength: $0, direction: press.wrappedValue.leanDirection) })
    }

    /// Goes on to the next or the one before of the directions 15 degrees apart.
    private func turn(by steps: Double) {
        let direction = (press.wrappedValue.leanDirection / 15).rounded() * 15 + steps * 15
        press.wrappedValue.setLean(strength: press.wrappedValue.leanStrength, direction: direction)
    }
}

/// A round pad with a knob: the further from the middle, the more the stamp leans, and it is pressed harder
/// on the side the knob is on. VoiceOver reads the steppers beside it instead, which set the same.
private struct LeanControl: View {
    @Binding var press: InkPress
    private static let knobDiameter: CGFloat = 16
    /// How far an arrow key moves the knob.
    private static let keyStep = 0.05

    var body: some View {
        GeometryReader { geometry in
            let middle = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            // The knob stays on the pad.
            let radius = min(middle.x, middle.y) - Self.knobDiameter / 2
            let knob = CGPoint(x: middle.x + press.lean.x * radius, y: middle.y - press.lean.y * radius)
            ZStack {
                Circle().fill(.quaternary.opacity(0.5))
                Circle().stroke(.secondary.opacity(0.5))
                Path { path in
                    path.move(to: CGPoint(x: middle.x - radius, y: middle.y))
                    path.addLine(to: CGPoint(x: middle.x + radius, y: middle.y))
                    path.move(to: CGPoint(x: middle.x, y: middle.y - radius))
                    path.addLine(to: CGPoint(x: middle.x, y: middle.y + radius))
                }
                .stroke(.secondary.opacity(0.4))
                Path { path in
                    path.move(to: middle)
                    path.addLine(to: knob)
                }
                .stroke(Color.accentColor, lineWidth: 2)
                Circle().fill(Color.accentColor)
                    .frame(width: Self.knobDiameter, height: Self.knobDiameter)
                    .position(knob)
            }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                move(to: SIMD2((drag.location.x - middle.x) / radius, (middle.y - drag.location.y) / radius))
            })
        }
        .focusable()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { key in
            let step: SIMD2<Double> = switch key.key {
            case .leftArrow: SIMD2(-Self.keyStep, 0)
            case .rightArrow: SIMD2(Self.keyStep, 0)
            case .upArrow: SIMD2(0, Self.keyStep)
            default: SIMD2(0, -Self.keyStep)
            }
            move(to: press.lean + step)
            return .handled
        }
        .help(Text("Drag toward the side that is pressed harder."))
        .accessibilityHidden(true)
    }

    /// Moves the knob, but not off the pad. Near the middle it snaps there, as pressing evenly is hard to hit.
    private func move(to lean: SIMD2<Double>) {
        let strength = (lean * lean).sum().squareRoot()
        press.setLean(strength: strength < 0.04 ? 0 : strength, direction: atan2(lean.y, lean.x) * 180 / .pi)
    }
}
