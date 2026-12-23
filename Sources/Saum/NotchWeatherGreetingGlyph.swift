import SwiftUI
import SaumCore

/// Minimalist Apple-style daily weather greeting surface anchored symmetrically around the hardware notch.
/// Uses the left/right camera wings for condition glyph + temperature and daily range (or rain probability)
/// when menu bar space permits, gracefully tucking beneath the cutout on crowded menu bars.
struct NotchWeatherGreetingCard: View {
    let notice: WeatherGreetingNotice
    let language: AppLanguage
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let wingWidth: CGFloat?
    let detailsRevealed: Bool
    let reduceMotion: Bool

    static let wideDetailsHeight: CGFloat = 38
    static let crowdedDetailsHeight: CGFloat = 54

    static func wingWidth(cutout: CGRect, bar: CGRect, statusFrames: [CGRect]) -> CGFloat? {
        // Reserve outer corner clearance beyond each wing so the island never touches neighboring status items.
        let available = NotchRestingLayout.sideClearance(cutout: cutout, menuBar: bar, statusFrames: statusFrames) - 10
        return available >= 54 ? min(82, available) : nil
    }

    private var snapshot: WeatherSnapshot { notice.snapshot }

    private var showsRainProbability: Bool {
        notice.tone == .rain && snapshot.precipitationProbability >= 20
    }

    var body: some View {
        Group {
            if let wingWidth {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        leadingWeatherReadout(compact: false)
                            .padding(.horizontal, 6)
                            .frame(width: wingWidth)
                        Color.clear
                            .frame(width: notchWidth)
                        trailingWeatherMetric(compact: false)
                            .padding(.horizontal, 6)
                            .frame(width: wingWidth)
                    }
                    .frame(height: notchHeight)

                    greetingSummaryLine(compact: false)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 6)
                        .frame(height: Self.wideDetailsHeight, alignment: .center)
                        .modifier(NotchDetailsReveal(revealed: detailsRevealed, reduceMotion: reduceMotion))
                }
            } else {
                VStack(spacing: 3) {
                    HStack(spacing: 4) {
                        leadingWeatherReadout(compact: true)
                        Spacer(minLength: 4)
                        trailingWeatherMetric(compact: true)
                    }
                    .frame(height: 20)

                    greetingSummaryLine(compact: true)
                        .frame(height: 18, alignment: .center)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 9)
                .frame(width: notchWidth)
                .modifier(NotchDetailsReveal(revealed: detailsRevealed, reduceMotion: reduceMotion))
                .padding(.top, notchHeight + 2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("notch.weather.greeting")
        .accessibilityLabel(Text(verbatim: accessibilityDescription))
    }

    private func leadingWeatherReadout(compact: Bool) -> some View {
        HStack(spacing: compact ? 3.5 : 4.5) {
            NotchWeatherConditionGlyph(
                condition: snapshot.condition,
                isDay: snapshot.isDay,
                compact: compact,
                reduceMotion: reduceMotion
            )
            Text(verbatim: formattedTemperature(snapshot.temperatureC))
                .font(.system(size: compact ? 11.5 : 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
    }

    @ViewBuilder
    private func trailingWeatherMetric(compact: Bool) -> some View {
        if showsRainProbability {
            HStack(spacing: 2.5) {
                Image(systemName: "drop.fill")
                    .font(.system(size: compact ? 8.5 : 9.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.42, green: 0.78, blue: 1.0))
                Text(verbatim: "\(snapshot.precipitationProbability)%")
                    .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.88))
                    .monospacedDigit()
            }
            .lineLimit(1)
            .fixedSize()
        } else {
            HStack(spacing: 1.5) {
                Text(verbatim: formattedTemperature(snapshot.dailyLowC))
                    .foregroundStyle(.white.opacity(0.54))
                Text(verbatim: "–")
                    .foregroundStyle(.white.opacity(0.34))
                Text(verbatim: formattedTemperature(snapshot.dailyHighC))
                    .foregroundStyle(.white.opacity(0.90))
            }
            .font(.system(size: compact ? 10 : 11, weight: .medium, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        }
    }

    private func greetingSummaryLine(compact: Bool) -> some View {
        let greeting = Text(verbatim: notice.greeting)
            .font(.system(size: compact ? 11 : 12, weight: NotchType.titleWeight(for: language)))
            .foregroundStyle(.white.opacity(0.96))
        let separator = Text(verbatim: " · ")
            .foregroundStyle(.white.opacity(0.38))
        let advice = Text(verbatim: notice.advice)
            .foregroundStyle(.white.opacity(0.84))
        return Text("\(greeting)\(separator)\(advice)")
            .font(.system(size: compact ? 11 : 12, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .multilineTextAlignment(.center)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .center)
    }

    private func formattedTemperature(_ celsius: Double) -> String {
        Measurement(value: celsius, unit: UnitTemperature.celsius)
            .formatted(
                .measurement(
                    width: .narrow,
                    usage: .weather,
                    numberFormatStyle: .number.precision(.fractionLength(0))
                )
            )
    }

    private var accessibilityDescription: String {
        let base = L10n.format(
            "notch.weather.a11y_fmt",
            language: language,
            notice.summaryLine,
            formattedTemperature(snapshot.temperatureC),
            formattedTemperature(snapshot.dailyHighC),
            formattedTemperature(snapshot.dailyLowC)
        )
        let city = snapshot.cityName.trimmingCharacters(in: .whitespacesAndNewlines)
        return city.isEmpty ? base : "\(city)，\(base)"
    }
}

/// Single-shot spring entrance for native SF Symbol weather glyphs (zero looping timers, static under Reduce Motion).
private struct NotchWeatherConditionGlyph: View {
    let condition: WeatherCondition
    let isDay: Bool
    let compact: Bool
    let reduceMotion: Bool
    @State private var settled = false

    private var primaryTint: Color {
        switch condition {
        case .clear:
            return isDay
                ? Color(red: 1.0, green: 0.80, blue: 0.28)
                : Color(red: 0.78, green: 0.86, blue: 1.0)
        case .partlyCloudy:
            return .white.opacity(0.94)
        case .cloudy, .fog:
            return .white.opacity(0.86)
        case .drizzle, .rain:
            return .white.opacity(0.92)
        case .snow:
            return .white.opacity(0.95)
        case .thunderstorm:
            return .white.opacity(0.94)
        }
    }

    private var secondaryTint: Color {
        switch condition {
        case .clear:
            return primaryTint
        case .partlyCloudy:
            return isDay
                ? Color(red: 1.0, green: 0.80, blue: 0.28)
                : Color(red: 0.74, green: 0.84, blue: 1.0)
        case .cloudy:
            return .white.opacity(0.68)
        case .fog:
            return .white.opacity(0.56)
        case .drizzle, .rain:
            return Color(red: 0.42, green: 0.78, blue: 1.0)
        case .snow:
            return Color(red: 0.64, green: 0.90, blue: 1.0)
        case .thunderstorm:
            return Color(red: 1.0, green: 0.84, blue: 0.28)
        }
    }

    private var tertiaryTint: Color {
        condition == .thunderstorm ? Color(red: 0.42, green: 0.78, blue: 1.0) : secondaryTint
    }

    var body: some View {
        let active = settled || reduceMotion
        let symbolSize: CGFloat = compact ? 12.5 : 14.5

        ZStack {
            if condition == .clear {
                Image(systemName: condition.symbolName(isDay: isDay))
                    .font(.system(size: symbolSize, weight: .medium))
                    .foregroundStyle(
                        isDay
                            ? LinearGradient(
                                colors: [Color(red: 1.0, green: 0.86, blue: 0.34), Color(red: 1.0, green: 0.72, blue: 0.16)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            : LinearGradient(
                                colors: [Color(red: 0.84, green: 0.90, blue: 1.0), Color(red: 0.66, green: 0.78, blue: 1.0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
                    .opacity(active ? 1.0 : 0.72)
            } else {
                Image(systemName: condition.symbolName(isDay: isDay))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(primaryTint, secondaryTint, tertiaryTint)
                    .font(.system(size: symbolSize, weight: .medium))
                    .opacity(active ? 1.0 : 0.72)
            }
        }
        .frame(width: compact ? 16 : 18, height: compact ? 16 : 18)
        .scaleEffect(active ? 1.0 : 0.94)
        .onAppear {
            guard !reduceMotion else {
                settled = true
                return
            }
            withAnimation(.spring(duration: 0.26, bounce: 0.10).delay(0.05)) {
                settled = true
            }
        }
        .accessibilityHidden(true)
    }
}
