import Charts
import SwiftUI

/// Home's tile surface and sparkline. Home uses the app's own fill, border, radii, type and ink, so
/// it reads as part of Skills Atlas rather than a separate dashboard. Warnings keep the warning
/// colour, so orange still means "look here".
enum Deck {
    /// Cards and tiles take the app's inset fill, border (AtlasColor.border) and radii
    /// (AtlasRadius.card, .tile), so Home matches Discover below it and every other page.
    static let surface = AtlasColor.inset
}

/// A line of daily values with no axes: the shape of a trend, at a glance. Ink, like the Activity
/// page's bars.
struct Sparkline: View {
    let values: [Double]

    var body: some View {
        Chart {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                AreaMark(x: .value("Day", index), y: .value("Uses", value))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(AtlasColor.ink.opacity(0.08))
                LineMark(x: .value("Day", index), y: .value("Uses", value))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(AtlasColor.ink.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...max(values.max() ?? 1, 1))
        .accessibilityHidden(true)
    }
}
