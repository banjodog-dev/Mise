import SwiftUI

struct MacroChartView: View {
    let macros: MacroSummary

    var body: some View {
        VStack(spacing: 12) {
            // Calorie total
            HStack {
                Text("\(Int(macros.calories))")
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                VStack(alignment: .leading) {
                    Text("kcal")
                        .font(.title3.weight(.semibold))
                    Text("per serving")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            // Macro bars
            VStack(spacing: 8) {
                MacroBar(label: "Protein", value: macros.protein, color: .blue)
                MacroBar(label: "Carbs", value: macros.carbs, color: .orange)
                MacroBar(label: "Fat", value: macros.fat, color: .yellow)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

private struct MacroBar: View {
    let label: String
    let value: Double
    let color: Color

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.subheadline)
                .frame(width: 60, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(color.opacity(0.2))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(color)
                        .frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 12)

            Text("\(Int(value))g")
                .font(.subheadline.monospacedDigit())
                .frame(width: 44, alignment: .trailing)
        }
    }

    // Cap bar at 100g for display
    private var fraction: CGFloat { min(value / 100, 1.0) }
}

#Preview {
    MacroChartView(macros: MacroSummary(calories: 540, protein: 35, carbs: 48, fat: 22))
        .padding()
}
