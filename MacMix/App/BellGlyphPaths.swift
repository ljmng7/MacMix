//
//  BellGlyphPaths.swift
//  MacMix
//

import CoreGraphics

/// The filled bell and its clapper as separate shapes, so the clapper can swing on its
/// own. The outline is SF Symbols' `bell.fill`.
enum BellGlyphPaths {
    /// The bell without its clapper. Drawn in a 81.435 × 73.337 box, y up.
    static func body() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 6.613, y: 0))
        p.addLine(to: CGPoint(x: 74.822, y: 0))
        p.addCurve(to: CGPoint(x: 79.68, y: 1.462), control1: CGPoint(x: 76.89, y: 0), control2: CGPoint(x: 78.509, y: 0.487))
        p.addCurve(to: CGPoint(x: 81.435, y: 5.356), control1: CGPoint(x: 80.85, y: 2.437), control2: CGPoint(x: 81.435, y: 3.735))
        p.addCurve(to: CGPoint(x: 80.198, y: 9.557), control1: CGPoint(x: 81.435, y: 6.804), control2: CGPoint(x: 81.023, y: 8.204))
        p.addCurve(to: CGPoint(x: 77.096, y: 13.52), control1: CGPoint(x: 79.373, y: 10.91), control2: CGPoint(x: 78.339, y: 12.231))
        p.addCurve(to: CGPoint(x: 73.371, y: 17.375), control1: CGPoint(x: 75.853, y: 14.808), control2: CGPoint(x: 74.611, y: 16.094))
        p.addCurve(to: CGPoint(x: 71.134, y: 21.203), control1: CGPoint(x: 72.414, y: 18.347), control2: CGPoint(x: 71.669, y: 19.623))
        p.addCurve(to: CGPoint(x: 69.939, y: 26.268), control1: CGPoint(x: 70.6, y: 22.783), control2: CGPoint(x: 70.202, y: 24.471))
        p.addCurve(to: CGPoint(x: 69.354, y: 31.522), control1: CGPoint(x: 69.677, y: 28.065), control2: CGPoint(x: 69.482, y: 29.816))
        p.addCurve(to: CGPoint(x: 67.517, y: 46.108), control1: CGPoint(x: 69.247, y: 36.976), control2: CGPoint(x: 68.635, y: 41.838))
        p.addCurve(to: CGPoint(x: 62.358, y: 56.877), control1: CGPoint(x: 66.4, y: 50.379), control2: CGPoint(x: 64.68, y: 53.969))
        p.addCurve(to: CGPoint(x: 53.188, y: 63.29), control1: CGPoint(x: 60.036, y: 59.785), control2: CGPoint(x: 56.979, y: 61.922))
        p.addCurve(to: CGPoint(x: 48.715, y: 70.423), control1: CGPoint(x: 52.371, y: 66.103), control2: CGPoint(x: 50.88, y: 68.481))
        p.addCurve(to: CGPoint(x: 40.696, y: 73.337), control1: CGPoint(x: 46.55, y: 72.366), control2: CGPoint(x: 43.877, y: 73.337))
        p.addCurve(to: CGPoint(x: 32.719, y: 70.423), control1: CGPoint(x: 37.544, y: 73.337), control2: CGPoint(x: 34.885, y: 72.366))
        p.addCurve(to: CGPoint(x: 28.247, y: 63.29), control1: CGPoint(x: 30.553, y: 68.481), control2: CGPoint(x: 29.063, y: 66.103))
        p.addCurve(to: CGPoint(x: 19.056, y: 56.877), control1: CGPoint(x: 24.456, y: 61.922), control2: CGPoint(x: 21.393, y: 59.785))
        p.addCurve(to: CGPoint(x: 13.897, y: 46.108), control1: CGPoint(x: 16.72, y: 53.969), control2: CGPoint(x: 15, y: 50.379))
        p.addCurve(to: CGPoint(x: 12.082, y: 31.522), control1: CGPoint(x: 12.794, y: 41.838), control2: CGPoint(x: 12.189, y: 36.976))
        p.addCurve(to: CGPoint(x: 11.496, y: 26.268), control1: CGPoint(x: 11.954, y: 29.816), control2: CGPoint(x: 11.758, y: 28.065))
        p.addCurve(to: CGPoint(x: 10.301, y: 21.203), control1: CGPoint(x: 11.233, y: 24.471), control2: CGPoint(x: 10.835, y: 22.783))
        p.addCurve(to: CGPoint(x: 8.064, y: 17.375), control1: CGPoint(x: 9.767, y: 19.623), control2: CGPoint(x: 9.021, y: 18.347))
        p.addCurve(to: CGPoint(x: 4.339, y: 13.52), control1: CGPoint(x: 6.824, y: 16.094), control2: CGPoint(x: 5.582, y: 14.808))
        p.addCurve(to: CGPoint(x: 1.237, y: 9.557), control1: CGPoint(x: 3.096, y: 12.231), control2: CGPoint(x: 2.062, y: 10.91))
        p.addCurve(to: CGPoint(x: 0, y: 5.356), control1: CGPoint(x: 0.412, y: 8.204), control2: CGPoint(x: 0, y: 6.804))
        p.addCurve(to: CGPoint(x: 1.756, y: 1.462), control1: CGPoint(x: 0, y: 3.735), control2: CGPoint(x: 0.585, y: 2.437))
        p.addCurve(to: CGPoint(x: 6.613, y: 0), control1: CGPoint(x: 2.926, y: 0.487), control2: CGPoint(x: 4.545, y: 0))
        p.closeSubpath()
        return p
    }

    /// The clapper, a half-disc with its flat side up. Drawn in a 26.545 × 11.414 box, y up.
    static func clapper() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 13.251, y: 0))
        p.addCurve(to: CGPoint(x: 19.836, y: 1.597), control1: CGPoint(x: 15.706, y: 0), control2: CGPoint(x: 17.901, y: 0.532))
        p.addCurve(to: CGPoint(x: 24.492, y: 5.788), control1: CGPoint(x: 21.771, y: 2.661), control2: CGPoint(x: 23.323, y: 4.058))
        p.addCurve(to: CGPoint(x: 26.545, y: 11.414), control1: CGPoint(x: 25.661, y: 7.517), control2: CGPoint(x: 26.346, y: 9.392))
        p.addLine(to: CGPoint(x: 0, y: 11.414))
        p.addCurve(to: CGPoint(x: 2.032, y: 5.788), control1: CGPoint(x: 0.172, y: 9.392), control2: CGPoint(x: 0.849, y: 7.517))
        p.addCurve(to: CGPoint(x: 6.709, y: 1.597), control1: CGPoint(x: 3.215, y: 4.058), control2: CGPoint(x: 4.774, y: 2.661))
        p.addCurve(to: CGPoint(x: 13.251, y: 0), control1: CGPoint(x: 8.644, y: 0.532), control2: CGPoint(x: 10.825, y: 0))
        p.closeSubpath()
        return p
    }
}
