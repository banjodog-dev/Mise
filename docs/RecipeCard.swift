import SwiftUI

// iOS 26+ — Recipe card aligned to the Liquid Glass language WITHOUT
// glass-ifying the content.
//
// THE PRINCIPLE
//  Glass is for the floating CONTROL layer, never for content. The card stays
//  opaque (it's content). What unifies it with the rest of the app is:
//    1. The small controls floating on the photo (share, category, play) become
//       real glass — the same .glassEffect as the toolbar capsule.
//    2. The card uses concentric corners + a soft shadow for separation.
//    3. The hard orange border is GONE — orange survives only as an accent
//       (play glyph, rating stars). A 1px brand perimeter is a pre-glass idiom.
//
//  DO NOT put .glassEffect on the card container or behind the title text.
//  Only the three floating badges are glass.

struct RecipeCard: View {
    let title: String
    let kcal: Int
    let servings: Int
    let categoryEmoji: String
    var rating: Int? = nil           // 0...5; nil hides the row
    var accent: Color = .orange

    private let cardRadius: CGFloat = 22

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            thumbnail
            info
        }
        .background(Color(.systemBackground))
        // Concentric corners for free: clipping the whole card rounds the
        // thumbnail's top corners and the info block's bottom corners to the
        // SAME radius, so they nest. (If you ever inset a sub-element, its
        // radius = cardRadius - inset to stay concentric.)
        .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
        // Separation comes from a soft shadow, not a hard orange stroke.
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }

    private var thumbnail: some View {
        Color.gray                    // replace with AsyncImage / video frame
            .aspectRatio(4.0 / 3.0, contentMode: .fill)
            .frame(maxWidth: .infinity)
            .clipped()
            .overlay(alignment: .topLeading)  { shareBadge.padding(10) }
            .overlay(alignment: .topTrailing) { categoryBadge.padding(10) }
            .overlay { playButton }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)      // sans bold — keep the serif for nav titles
                .lineLimit(2)
            Text("\(kcal) kcal · \(servings) serv.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let rating {
                HStack(spacing: 2) {
                    ForEach(0..<5, id: \.self) { i in
                        Image(systemName: i < rating ? "star.fill" : "star")
                            .font(.caption)
                            .foregroundStyle(accent)   // orange as accent
                    }
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }

    // MARK: - Floating glass controls (the ONLY glass on the card)

    private var shareBadge: some View {
        Image(systemName: "arrow.up.right")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 34, height: 34)
            .glassEffect(.regular.interactive(), in: .circle)
        // OPTIONAL personality: tint ONE badge's glass (not a fill — keeps
        // refraction). Use sparingly, one per card max:
        // .glassEffect(.regular.tint(accent.opacity(0.25)).interactive(), in: .circle)
    }

    private var categoryBadge: some View {
        Text(categoryEmoji)            // emoji carries its own colour
            .font(.system(size: 16))
            .frame(width: 34, height: 34)
            .glassEffect(.regular.interactive(), in: .circle)
    }

    private var playButton: some View {
        Image(systemName: "play.fill")
            .font(.system(size: 18))
            .foregroundStyle(accent)   // orange accent, demoted from the border
            .frame(width: 56, height: 56)
            .glassEffect(.regular.interactive(), in: .circle)
    }
}

#Preview {
    ScrollView {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 16) {
            RecipeCard(title: "Korean Popcorn Chicken", kcal: 620, servings: 4,
                       categoryEmoji: "🍝")
            RecipeCard(title: "Cottage Cheese Chocolate Fudge Bites", kcal: 160,
                       servings: 4, categoryEmoji: "🍰", rating: 3)
        }
        .padding()
    }
}
