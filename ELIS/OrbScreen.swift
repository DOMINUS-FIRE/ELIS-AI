import SwiftUI
import UIKit

@MainActor
struct OrbScreen: View {
    @ObservedObject var assistant: Assistant
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visibility = 0.0
    @State private var wavesVisible = false
    @State private var startedAt = Date()
    @State private var settings = false

    var body: some View {
        GeometryReader { geo in
            let diameter = min(geo.size.width * 0.57, geo.size.height * 0.34, 235)
            ZStack {
                Color(red: 0.025, green: 0.038, blue: 0.059).ignoresSafeArea()
                RadialGradient(colors: [Color(red: 0.045, green: 0.12, blue: 0.18), .clear],
                               center: .center, startRadius: 0, endRadius: 320)
                    .ignoresSafeArea()
                ZStack {
                    // The clock stays continuous across listen/think/speak changes.
                    // Activation is animated independently of the clock.
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !wavesVisible || reduceMotion)) { ctx in
                        WaveField(t: reduceMotion ? 0 : max(0, ctx.date.timeIntervalSince(startedAt)),
                                  diameter: diameter,
                                  level: max(0, min(1, assistant.level)),
                                  processing: assistant.phase == .thinking || assistant.phase == .preparing ? 1 : 0)
                            .animation(.easeOut(duration: 0.16), value: assistant.level)
                            .animation(.easeInOut(duration: 0.35), value: assistant.phase)
                    }
                    .frame(width: diameter * 2.08, height: diameter * 2.08)
                    .scaleEffect(CGFloat(0.58 + 0.42 * visibility))
                    .opacity(visibility)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                    OrbControl(diameter: diameter, active: visibility, level: assistant.level, reduceMotion: reduceMotion) {
                        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                        assistant.orbTapped()
                    }
                    .accessibilityLabel(assistant.phase == .speaking ? "Прервать речь" : (assistant.isActive ? "Выключить Элис" : "Включить Элис"))
                    .accessibilityHint("Начать или завершить голосовой разговор")
                    .accessibilityValue(assistant.phase.label)
                }
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            assistant.stop()
                            settings = true
                        } label: {
                            Image(systemName: "gearshape")
                                .font(.system(size: 20, weight: .regular))
                                .foregroundStyle(.white.opacity(0.72))
                                .frame(width: 48, height: 48)
                                .background(.white.opacity(0.045), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Настройки и разрешения")
                        .disabled(assistant.phase == .preparing)
                        .opacity(assistant.phase == .preparing ? 0.35 : 1)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 16)
                    Spacer()
                    VStack(spacing: 12) {
                        if let loading = assistant.loading {
                            VStack(alignment: .leading, spacing: 11) {
                                HStack {
                                    Text(loading.title).font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                    if let fraction = loading.fraction {
                                        Text("\(Int((fraction * 100).rounded()))%")
                                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(.cyan)
                                    }
                                }
                                if let fraction = loading.fraction {
                                    ProgressView(value: fraction).tint(.cyan)
                                        .animation(.linear(duration: 0.18), value: fraction)
                                } else {
                                    ProgressView().tint(.cyan).frame(maxWidth: .infinity)
                                }
                                if let detail = loading.detail {
                                    Text(detail).font(.system(size: 13)).foregroundStyle(.white.opacity(0.55))
                                }
                            }
                            .padding(18)
                            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))
                            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.10)))
                            .padding(.horizontal, 30)
                        } else {
                            Text(assistant.isActive ? assistant.phase.label : "Элис")
                                .font(.system(size: 19, weight: .medium, design: .rounded))
                                .foregroundStyle(.white.opacity(0.84))
                            if let heard = assistant.lastHeard, assistant.isActive {
                                Text("«" + heard + "»").font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.45))
                                    .multilineTextAlignment(.center).lineLimit(2)
                                    .padding(.horizontal, 26)
                            }
                            if let message = assistant.message {
                                Text(message).font(.system(size: 14))
                                    .foregroundStyle(.white.opacity(0.65))
                                    .multilineTextAlignment(.center).lineLimit(4)
                                    .padding(.horizontal, 26)
                            }
                        }
                    }
                    .padding(.bottom, 34)
                    .accessibilityAddTraits(.updatesFrequently)
                    .allowsHitTesting(false)
                }
                .animation(.easeInOut(duration: 0.22), value: assistant.phase)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .sheet(isPresented: $settings) { PermissionScreen(assistant: assistant) }
        .task(id: assistant.isActive) {
            if assistant.isActive {
                if !wavesVisible { startedAt = Date() }
                wavesVisible = true
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.48, dampingFraction: 0.84)) {
                    visibility = 1
                }
            } else {
                withAnimation(.easeInOut(duration: reduceMotion ? 0.15 : 0.36)) { visibility = 0 }
                try? await Task.sleep(nanoseconds: 420_000_000)
                if !Task.isCancelled && !assistant.isActive { wavesVisible = false }
            }
        }
    }
}

private struct OrbControl: View {
    let diameter: CGFloat
    let active: Double
    let level: Double
    let reduceMotion: Bool
    let action: () -> Void

    private func pulseScale(at time: Double) -> CGFloat {
        let phase: Double = time * 1.45
        let breathe: Double = sin(phase) * 0.022
        let activation: Double = active * 0.032
        let response: Double = level * 0.035
        let baseline: Double = 1.0 + activation
        let animated: Double = baseline + breathe
        return CGFloat(animated + response)
    }

    private var glowRadius: CGFloat {
        CGFloat(24.0 + 16.0 * active)
    }

    var body: some View {
        Button(action: action) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { ctx in
                let t: Double = reduceMotion ? 0 : ctx.date.timeIntervalSinceReferenceDate
                let scale = pulseScale(at: t)
                OrbCore(diameter: diameter, active: active, level: level, t: t)
                    .frame(width: diameter, height: diameter)
                    .scaleEffect(scale)
                    .shadow(color: Color.cyan.opacity(0.12 + 0.24 * active), radius: glowRadius)
                    .contentShape(Circle())
            }
        }
        .buttonStyle(OrbPressStyle(reduceMotion: reduceMotion))
    }
}

// A luminous, icon-free glass sphere: separate light, depth and refraction layers.
private struct OrbCore: View {
    let diameter: CGFloat
    let active: Double
    let level: Double
    let t: Double
    private var blueCenter: UnitPoint { UnitPoint(x: CGFloat(0.25 + 0.14 * sin(t * 0.64)), y: CGFloat(0.27 + 0.10 * cos(t * 0.52))) }
    private var purpleCenter: UnitPoint { UnitPoint(x: CGFloat(0.74 + 0.15 * cos(t * 0.48)), y: CGFloat(0.77 + 0.12 * sin(t * 0.63))) }
    private var highlightCenter: UnitPoint { UnitPoint(x: CGFloat(0.34 + 0.09 * sin(t * 0.64)), y: CGFloat(0.20 + 0.06 * cos(t * 0.52))) }
    private var rimAngle: Double { (t * 8).truncatingRemainder(dividingBy: 360) }
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [
                Color(red: 0.10, green: 0.24, blue: 0.40),
                Color(red: 0.045, green: 0.09, blue: 0.20),
                Color(red: 0.012, green: 0.027, blue: 0.075)
            ], center: .topLeading, startRadius: 0, endRadius: diameter * 0.87))
            Circle().fill(RadialGradient(colors: [
                Color(red: 0.18, green: 0.84, blue: 0.93).opacity(0.72 + active * 0.25),
                Color(red: 0.095, green: 0.43, blue: 0.78).opacity(0.30 + active * 0.30),
                .clear
            ], center: blueCenter, startRadius: 1, endRadius: diameter * 0.63))
            Circle().fill(RadialGradient(colors: [
                Color(red: 0.67, green: 0.20, blue: 0.91).opacity(0.40 + active * 0.25),
                .clear
            ], center: purpleCenter, startRadius: 0, endRadius: diameter * 0.61))
            Circle().fill(RadialGradient(colors: [
                .white.opacity(0.76 + active * 0.20), Color.cyan.opacity(0.16), .clear
            ], center: highlightCenter, startRadius: 0, endRadius: diameter * 0.27))
            Canvas { context, size in
                let cx = size.width / 2, cy = size.height / 2
                for index in 0..<4 {
                    let i = CGFloat(index)
                    var path = Path()
                    path.addEllipse(in: CGRect(x: cx - size.width * (0.50 - i * 0.043),
                                               y: cy - size.height * (0.18 + i * 0.035),
                                               width: size.width * (1 - i * 0.086),
                                               height: size.height * (0.36 + i * 0.07)))
                    var layer = context
                    layer.translateBy(x: cx, y: cy)
                    layer.rotate(by: .degrees(-27 + Double(index) * 17 + 14 * sin(t * 0.42 + Double(index))))
                    layer.translateBy(x: -cx, y: -cy)
                    layer.stroke(path, with: .linearGradient(Gradient(colors: [
                        .white.opacity(0.12 + active * 0.25), .cyan.opacity(0.31 + active * 0.22), .purple.opacity(0.12)
                    ]), startPoint: .init(x: 0, y: 0), endPoint: .init(x: size.width, y: size.height)),
                                 lineWidth: 0.9 + CGFloat(active) * 0.5)
                }
            }.clipShape(Circle()).opacity(0.65 + active * 0.35)
            Circle().strokeBorder(AngularGradient(colors: [.white.opacity(0.55), .cyan.opacity(0.84), .blue.opacity(0.20), .purple.opacity(0.78), .white.opacity(0.55)], center: .center, startAngle: .degrees(-105 + rimAngle), endAngle: .degrees(255 + rimAngle)), lineWidth: 1.4)
            Circle().strokeBorder(.white.opacity(0.09), lineWidth: 1).padding(5)
        }
        .brightness(active * 0.05 + level * 0.025)
    }
}

private struct OrbPressStyle: ButtonStyle {
    let reduceMotion: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.91 : 1)
            .animation(.spring(response: 0.30, dampingFraction: 0.77), value: configuration.isPressed)
    }
}

private struct WaveField: View, Animatable {
    let t: Double
    let diameter: CGFloat
    var level: Double
    var processing: Double

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(level, processing) }
        set { level = newValue.first; processing = newValue.second }
    }

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let power = max(0.0, min(1.0, level))
            let thought = max(0.0, min(1.0, processing))
            let amplitude = 0.032 + power * 0.098 + thought * 0.018
            for layer in 0..<3 {
                let l = Double(layer)
                let radius = Double(diameter) * (0.55 + l * 0.085)
                // Never multiply wall-clock time by a state-dependent frequency.
                // All waves use a stable phase and interpolate only their amplitude.
                let aPhase = t * 1.05 + l * 0.58
                var path = Path()
                for i in 0...96 {
                    let a = Double(i) / 96 * .pi * 2
                    let wave = sin(a * (4 + l) + aPhase) * 0.56
                        + sin(a * 2 - t * 0.85 + l * 0.8) * 0.28
                        + sin(a * 7 + t * 0.60 - l) * 0.16
                    let r = radius * (1 + amplitude * wave)
                    let p = CGPoint(x: center.x + CGFloat(cos(a) * r), y: center.y + CGFloat(sin(a) * r))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                path.closeSubpath()
                let tint = layer.isMultiple(of: 2)
                    ? Color(red: 0.22, green: 0.89, blue: 0.81)
                    : Color(red: 0.31, green: 0.63, blue: 1)
                let opacity = (0.70 - l * 0.15) * (0.70 + power * 0.30)
                context.stroke(path, with: .color(tint.opacity(opacity)),
                               style: StrokeStyle(lineWidth: CGFloat(1.75 - l * 0.20), lineCap: .round, lineJoin: .round))
            }
        }
    }
}
