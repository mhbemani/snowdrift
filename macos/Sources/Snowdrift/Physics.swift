import Foundation
/// Every tunable of the snow, in one place. Distances in points (pt), times in seconds, y down.
enum Physics {
    // Grid and limits
    static let colW: Float = 2                // a pile is a height per column this wide
    static let mapSize = 512                  // landing-map entries per screen (GPU limit: 4 KB for both maps)
    static let maxClumps = 800                // falling lumps alive at once
    static let tick: Double = 1.0 / 20        // growth and slumping run at 20 Hz
    // At 20 fps, four refreshes on a 75 Hz display take 53 ms; two on a 30 Hz display
    // take 67 ms. Allow those steps in full, but don't replay a long stall or sleep.
    static let maxFrameStep = 1.0 / 15

    // Growth
    static let fillTime: Float = 1067         // seconds for exposed snow to rise 10 pt (≈ 11 min to a window's full cover)
    static let fullAt: Float = 0.6            // a pile stops growing at this share of its max height *on average*,
                                              // so it stays lumpy instead of filling every column to a flat top
    static let maxSlope: Float = 1.0          // typical steepest height difference between neighbouring columns
    static let cohesion: ClosedRange<Float> = 0.7...2.0   // per spot, × maxSlope: snow is stickier in some places,
                                              // so slumping stops on its own and keeps natural bumps
    static let windowMax: Float = 10, dockMax: Float = 8, groundMax: Float = 24   // max pile heights

    // Lumps (loose snow in the air)
    static let gravity: Float = 900           // pt/s², slowed by air
    static let maxFall: Float = 350           // pt/s
    static let clumpMass: Float = 8           // pt² of snow that leaves an edge as one lump
    static let lumpReachCm: ClosedRange<Float> = 6...7    // lumps fade out within this fall distance

    // A window's snow slab
    static let slabGravity: Float = 3000      // pt/s²; hop height = speed²/(2·this): stop at 400 pt/s → ~27 pt
    static let breakLift: Float = 40          // a slab lifted higher than this breaks into lumps
    static let maxThrowCm: Float = 10         // snow thrown up by a stopping window rises at most this high

    // Sideways friction on a window
    static let staticFriction: Float = 0.7    // snow sticks while the window accelerates ≤ this·g
    static let kineticFriction: Float = 0.5   // once slipping, the slide slows at this·g
    static let sideSmoothing: Float = 0.08    // s; window speed is smoothed first (sample jitter)

    // How a window's snow wobbles (drawing only: where the snow is and how much doesn't change)
    static let leanGain: Float = 0.018        // a change of window speed leans the top: 400 pt/s → ~3 pt
    static let leanStiffness: Float = 150     // the lean's spring (≈ 2 Hz) …
    static let leanDamping: Float = 9         // … settling in about half a second
    static let leanMax: Float = 4             // pt the top may lean
    static let squashGain: Float = 0.007      // a hop landing at v pt/s squashes the snow by this·v …
    static let squashStiffness: Float = 220, squashDamping: Float = 11   // … then it bounces back

    // Mouse plow
    static let plowRadius: Float = 10         // the cursor pushes snow with a circle this big
    static let hillHeight: Float = 0.8        // a pushed hill's peak, at most this × the surface's max snow depth
    static let hillSteepness: Float = 0.8     // its steepest part rises this much per column (~22°): a gentle mound
    static let packedSettle: Float = 0.995    // per 20 Hz tick: packed snow loosens over ~10 s

    // Corners. Windows on macOS 26+ use Apple's continuous ("squircle") corner, measured on macOS 27 from a
    // screenshot (plain and toolbar windows alike): it bends like a 16 pt circle but eases in until 24 pt.
    // Earlier macOS: 10 pt (Apple's published value; not measured here). Points, so the same on any display.
    static let windowCornerRadius: Float = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? 16 : 10
    /// The continuous corner's drop at distance d from a window's side, as a share of the radius, sampled
    /// at d = (i + 0.5)/16 radii (one measured pixel row each, for the 16 pt corner); 0 beyond 1.5 radii.
    static let continuousCorner: [Float] = [0.9988, 0.6312, 0.4950, 0.4050, 0.3325, 0.2719, 0.2175, 0.1713, 0.1363, 0.1094, 0.0850, 0.0625, 0.0563, 0.0462, 0.0369, 0.0294, 0.0219, 0.0175, 0.0138, 0.0106, 0.0081, 0.0056, 0.0031, 0.0013, 0.0000]

    /// How much of a window corner's curve (by length, from the flat top toward the side) carries snow.
    static let cornerSnowShare: Float = 2.0 / 3
}
