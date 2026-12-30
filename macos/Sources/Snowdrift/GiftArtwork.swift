import SwiftUI

/// Render the little keepsakes once, on first opening Santa & Gifts. Only the thumbnails live
/// with the window; retaining even one crop of the sprite sheet would keep the whole atlas alive.
struct GiftArtwork {
    var sleigh: CGImage?
    var icons: [Visit.Surprise: CGImage] = [:]

    @MainActor static func make() -> GiftArtwork {
        var art = GiftArtwork()
        guard let atlas = VisitAtlas.images() else { return art }
        let sleigh = Image(decorative: atlas[Visit.Art.sleigh.rawValue], scale: 1).resizable().scaledToFit().frame(width: 72, height: 48)
        let renderer = ImageRenderer(content: sleigh)
        renderer.scale = 2
        art.sleigh = renderer.cgImage

        for surprise in Visit.Surprise.allCases {
            let icon = Canvas { context, _ in
                func draw(_ sprite: Visit.Sprite) {
                    var layer = context
                    layer.translateBy(x: CGFloat(sprite.x), y: CGFloat(sprite.y))
                    layer.rotate(by: .radians(Double(sprite.angle)))
                    if sprite.w < 0 { layer.scaleBy(x: -1, y: 1) }
                    let w = CGFloat(abs(sprite.w)), h = CGFloat(sprite.h)
                    layer.draw(Image(decorative: atlas[sprite.art], scale: 1), in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
                }
                func stamp(_ a: Visit.Art, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ angle: Float = 0) {
                    draw(Visit.Sprite(art: a.rawValue, x: x, y: y, w: w, h: h, angle: angle))
                }
                switch surprise {
                case .snowman:
                    let look = Visit.SnowLook(body: 0.5, head: 0.52, turn: 0.45, tilt: -0.08, eyeY: -1, spacing: 1,
                                              eyes: .eyesRound, nose: .carrot, scarf: .scarf, hat: .hat, buttons: true,
                                              back: .init(art: .twigFork, length: 0.9, angle: -0.3),
                                              front: .init(art: .twigSprig, length: 1, angle: 0))
                    var items: [Visit.Item] = []
                    look.draw(at: [33, 58], pose: .wave(1), squash: 1, into: &items)
                    for case .sprite(let s) in items { draw(s) }
                case .blizzard:
                    // On the desktop a blizzard is made of GPU particles, not an atlas sprite.
                    var gust = context.resolve(Image(systemName: "wind"))
                    gust.shading = .color(.white)
                    context.draw(gust, in: CGRect(x: 9, y: 15, width: 44, height: 32))
                    var flake = context.resolve(Image(systemName: "snowflake"))
                    flake.shading = .color(.white)
                    context.draw(flake, in: CGRect(x: 15, y: 38, width: 14, height: 14))
                    context.draw(flake, in: CGRect(x: 27, y: 8, width: 10, height: 10))
                case .snowball:
                    stamp(.splat0, 32, 32, 58, 58, -0.2)
                case .wish:
                    stamp(.streak, 23, 37, 38, 8, -0.48)
                    stamp(.star, 38, 27, 44, 44, 0.18)
                    stamp(.sparkle, 15, 24, 10, 10)
                    stamp(.sparkle, 29, 47, 12, 12)
                case .cane:
                    stamp(.cane, 30, 32, 19, 50, 0.43)
                    stamp(.glitter0, 15, 24, 10, 10)
                    stamp(.sparkle, 44, 40, 12, 12)
                }
            }.frame(width: 64, height: 64)
            let renderer = ImageRenderer(content: icon)
            renderer.scale = 2
            art.icons[surprise] = renderer.cgImage
        }
        return art
    }
}

extension Visit.Surprise {
    var title: String {
        switch self {
        case .snowman: "Round snowman"
        case .blizzard: "Blizzard"
        case .snowball: "Snowball fight"
        case .wish: "Wishing star"
        case .cane: "Magical candy cane"
        }
    }
}

struct GiftCard: View {
    let surprise: Visit.Surprise, image: CGImage?, count: Int
    private var found: Bool { count > 0 }
    private var detail: String { found ? "Found \(count)" : "Not found yet" }

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle().fill(SnowPreview.sky.gradient)
                if let image {
                    Image(decorative: image, scale: 2).resizable().scaledToFit()
                } else {
                    Image(systemName: "gift").foregroundStyle(.white)
                }
            }
            .frame(width: 64, height: 64)
            .saturation(found ? 1 : 0)
            .opacity(found ? 1 : 0.38)
            .overlay(alignment: .bottomTrailing) {
                if found {
                    Text("×\(count)").font(.caption.bold()).monospacedDigit().foregroundStyle(.white)
                        .padding(.horizontal, 4).frame(minHeight: 16)
                        .background(Color(red: 0.78, green: 0.2, blue: 0.24), in: Capsule())
                } else {
                    Image(systemName: "lock.circle.fill").symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .secondary).font(.body)
                }
            }
            Text(surprise.title).font(.callout.weight(.medium)).multilineTextAlignment(.center)
                .lineLimit(2).minimumScaleFactor(0.85).frame(height: 36)
            Text("\(surprise.chance)% chance").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(surprise.title)
        .accessibilityValue("\(detail), \(surprise.chance)% chance")
        .help("\(surprise.title) · \(detail)")
    }
}
