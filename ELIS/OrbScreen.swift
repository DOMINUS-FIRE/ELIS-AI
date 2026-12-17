import SwiftUI
import UIKit

struct OrbScreen: View {
    @ObservedObject var assistant: Assistant
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    @State private var visibility = 0.0
    @State private var wavesVisible = false
    @State private var startedAt = Date()

    var body: some View {
        GeometryReader { geo in
            let diameter = min(geo.size.width * 0.48, geo.size.height * 0.34, 214)
            ZStack {
                Color(red: 0.025, green: 0.038, blue: 0.059).ignoresSafeArea()
                RadialGradient(colors: [Color(red: 0.045, green: 0.12, blue: 0.18), .clear],
                               center: .center, startRadius: 0, endRadius: 320)
                    .ignoresSafeArea()
                TimelineView(.animation(minimumInterval: 1.0/60, paused: !wavesVisible || reduceMotion)) { ctx in
                    let t = reduceMotion ? 0 : max(0, ctx.date.timeIntervalSince(startedAt))
                    let isActive = assistant.isActive
                    ZStack {
                        WaveField(t: t, diameter: diameter, level: assistant.level,
                                  processing: assistant.phase == .thinking || assistant.phase == .preparing ? 1 : 0)
                            .frame(width: diameter * 2.15, height: diameter * 2.15)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: assistant.level)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: assistant.phase)
                            .opacity(visibility)
                            .scaleEffect(0.65 + 0.35 * visibility)
                            .allowsHitTesting(false)
                        Button {
                            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                            assistant.toggle()
                        } label: {
                            ZStack {
                                Circle().fill(
                                    RadialGradient(colors: isActive
                                        ? [Color(red: 0.18, green: 0.85, blue: 0.81), Color(red: 0.04, green: 0.35, blue: 0.47), Color(red: 0.035, green: 0.12, blue: 0.22)]
                                        : [Color(red: 0.10, green: 0.18, blue: 0.23), Color(red: 0.045, green: 0.085, blue: 0.13)],
                                        center: .topLeading, startRadius: 0, endRadius: diameter))
                                Circle().strokeBorder(
                                    LinearGradient(colors: [isActive ? .cyan.opacity(0.9) : .white.opacity(0.23), .white.opacity(0.04), .cyan.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing),
                                    lineWidth: 1.2)
                                Circle().strokeBorder(.white.opacity(isActive ? 0.14 : 0.045), lineWidth: 1)
                                    .padding(9)
                                Image(systemName: "mic.fill")
                                    .font(.system(size: diameter * 0.17, weight: .light))
                                    .foregroundStyle(.white.opacity(0.72))
                                    .opacity(1 - visibility)
                                    .scaleEffect(1 - 0.25 * visibility)
                                Image(systemName: "stop.fill")
                                    .font(.system(size: diameter * 0.16, weight: .light))
                                    .foregroundStyle(.white.opacity(0.94))
                                    .opacity(visibility)
                                    .scaleEffect(0.75 + 0.25 * visibility)
                            }
                            .frame(width: diameter, height: diameter)
                            .shadow(color: .cyan.opacity(isActive ? 0.22 : 0.035), radius: isActive ? 32 : 14)
                            .contentShape(Circle())
                        }
                        .buttonStyle(OrbPressStyle())
                        .accessibilityLabel(isActive ? "Выключить Элис" : "Включить Элис")
                        .accessibilityHint("Начать или завершить голосовой разговор")
                        .accessibilityValue(assistant.phase.label)
                    }
                    .animation(.easeInOut(duration: 0.35), value: isActive)
                }
                VStack {
                    Spacer()
                    if let message = assistant.message {
                        Text(message)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.65))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                            .padding(.bottom, 30)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                }
                .allowsHitTesting(false)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .task(id: assistant.isActive) {
            if assistant.isActive {
                if !wavesVisible { startedAt = Date() }
                wavesVisible = true
                withAnimation(reduceMotion ? nil : .spring(response: 0.48, dampingFraction: 0.88)) {
                    visibility = 1
                }
            } else {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.36)) {
                    visibility = 0
                }
                try? await Task.sleep(nanoseconds: 420_000_000)
                if !Task.isCancelled { wavesVisible = false }
            }
        }
    }
}

private struct OrbPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.91 : 1)
            .animation(.spring(response: 0.24, dampingFraction: 0.72), value: configuration.isPressed)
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
            let amplitude = 0.035 + power * 0.105 + processing * 0.025
            for layer in 0..<4 {
                let l = Double(layer)
                let radius = Double(diameter) * (0.53 + l * 0.083)
                let speed = 0.85
                var path = Path()
                for i in 0...200 {
                    let a = Double(i) / 200 * .pi * 2
                    let wave = sin(a * (4 + l) + t * speed + l * 1.1) * 0.56
                        + sin(a * 2 - t * 1.13 + l) * 0.28
                        + sin(a * 9 + t * 0.7 - l) * 0.16
                    let r = radius * (1 + amplitude * wave)
                    let p = CGPoint(x: center.x + CGFloat(cos(a) * r), y: center.y + CGFloat(sin(a) * r))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                path.closeSubpath()
                let tint = layer.isMultiple(of: 2) ? Color(red: 0.22, green: 0.89, blue: 0.81) : Color(red: 0.31, green: 0.63, blue: 1)
                let opacity = (0.65 - l * 0.13) * (0.62 + power * 0.38)
                context.stroke(path, with: .color(tint.opacity(opacity)), lineWidth: CGFloat(1.5 - l * 0.18))
            }
        }
    }
}
