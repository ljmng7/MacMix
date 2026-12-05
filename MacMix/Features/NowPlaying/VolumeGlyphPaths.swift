//
//  VolumeGlyphPaths.swift
//  MacMix
//

import CoreGraphics

/// The filled speaker and its three sound waves as separate shapes, so each wave can grow
/// and fade on its own. The outline is SF Symbols' `speaker.wave.3.fill`.
enum VolumeGlyphPaths {
    /// The speaker body. Drawn in a 15.2954 × 22.1191 box, y up.
    static func speaker() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 13.5376, y: 0))
        p.addCurve(to: CGPoint(x: 14.7949, y: 0.5005), control1: CGPoint(x: 14.0422, y: 0), control2: CGPoint(x: 14.4613, y: 0.1668))
        p.addCurve(to: CGPoint(x: 15.2954, y: 1.7456), control1: CGPoint(x: 15.1286, y: 0.8341), control2: CGPoint(x: 15.2954, y: 1.2492))
        p.addLine(to: CGPoint(x: 15.2954, y: 20.3247))
        p.addCurve(to: CGPoint(x: 14.7949, y: 21.5942), control1: CGPoint(x: 15.2954, y: 20.8211), control2: CGPoint(x: 15.1286, y: 21.2443))
        p.addCurve(to: CGPoint(x: 13.5254, y: 22.1191), control1: CGPoint(x: 14.4613, y: 21.9442), control2: CGPoint(x: 14.0381, y: 22.1191))
        p.addCurve(to: CGPoint(x: 12.6038, y: 21.9055), control1: CGPoint(x: 13.1917, y: 22.1191), control2: CGPoint(x: 12.8845, y: 22.0479))
        p.addCurve(to: CGPoint(x: 11.6577, y: 21.1792), control1: CGPoint(x: 12.323, y: 21.7631), control2: CGPoint(x: 12.0076, y: 21.521))
        p.addLine(to: CGPoint(x: 6.6406, y: 16.4917))
        p.addCurve(to: CGPoint(x: 6.3721, y: 16.394), control1: CGPoint(x: 6.5592, y: 16.4266), control2: CGPoint(x: 6.4697, y: 16.394))
        p.addLine(to: CGPoint(x: 2.9419, y: 16.394))
        p.addCurve(to: CGPoint(x: 0.7568, y: 15.6067), control1: CGPoint(x: 1.9897, y: 16.394), control2: CGPoint(x: 1.2614, y: 16.1316))
        p.addCurve(to: CGPoint(x: 0, y: 13.3179), control1: CGPoint(x: 0.2523, y: 15.0818), control2: CGPoint(x: 0, y: 14.3188))
        p.addLine(to: CGPoint(x: 0, y: 8.7891))
        p.addCurve(to: CGPoint(x: 0.7568, y: 6.4941), control1: CGPoint(x: 0, y: 7.7799), control2: CGPoint(x: 0.2523, y: 7.015))
        p.addCurve(to: CGPoint(x: 2.9419, y: 5.7129), control1: CGPoint(x: 1.2614, y: 5.9733), control2: CGPoint(x: 1.9897, y: 5.7129))
        p.addLine(to: CGPoint(x: 6.3721, y: 5.7129))
        p.addCurve(to: CGPoint(x: 6.6284, y: 5.6274), control1: CGPoint(x: 6.4779, y: 5.7129), control2: CGPoint(x: 6.5633, y: 5.6844))
        p.addLine(to: CGPoint(x: 11.6577, y: 0.8911))
        p.addCurve(to: CGPoint(x: 12.5854, y: 0.2136), control1: CGPoint(x: 11.9832, y: 0.5819), control2: CGPoint(x: 12.2925, y: 0.356))
        p.addCurve(to: CGPoint(x: 13.5376, y: 0), control1: CGPoint(x: 12.8784, y: 0.0712), control2: CGPoint(x: 13.1958, y: 0))
        p.closeSubpath()
        return p
    }

    /// The innermost wave. Drawn in a 4.0853 × 11.7635 box, y up.
    static func lowWave() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0.6551, y: 0.2482))
        p.addCurve(to: CGPoint(x: 1.6256, y: 0.0651), control1: CGPoint(x: 0.9562, y: 0.061), control2: CGPoint(x: 1.2797, y: 0))
        p.addCurve(to: CGPoint(x: 2.4495, y: 0.6022), control1: CGPoint(x: 1.9714, y: 0.1302), control2: CGPoint(x: 2.2461, y: 0.3092))
        p.addCurve(to: CGPoint(x: 3.6519, y: 3.0131), control1: CGPoint(x: 2.9622, y: 1.2939), control2: CGPoint(x: 3.363, y: 2.0976))
        p.addCurve(to: CGPoint(x: 4.0853, y: 5.8757), control1: CGPoint(x: 3.9408, y: 3.9286), control2: CGPoint(x: 4.0853, y: 4.8828))
        p.addCurve(to: CGPoint(x: 3.6519, y: 8.7504), control1: CGPoint(x: 4.0853, y: 6.8766), control2: CGPoint(x: 3.9408, y: 7.8349))
        p.addCurve(to: CGPoint(x: 2.4495, y: 11.1613), control1: CGPoint(x: 3.363, y: 9.6659), control2: CGPoint(x: 2.9622, y: 10.4696))
        p.addCurve(to: CGPoint(x: 1.6256, y: 11.6984), control1: CGPoint(x: 2.2461, y: 11.4543), control2: CGPoint(x: 1.9714, y: 11.6333))
        p.addCurve(to: CGPoint(x: 0.6551, y: 11.5031), control1: CGPoint(x: 1.2797, y: 11.7635), control2: CGPoint(x: 0.9562, y: 11.6984))
        p.addCurve(to: CGPoint(x: 0.057, y: 10.6059), control1: CGPoint(x: 0.3133, y: 11.2834), control2: CGPoint(x: 0.1139, y: 10.9843))
        p.addCurve(to: CGPoint(x: 0.3866, y: 9.3913), control1: CGPoint(x: 0, y: 10.2275), control2: CGPoint(x: 0.1099, y: 9.8226))
        p.addCurve(to: CGPoint(x: 1.1373, y: 7.7738), control1: CGPoint(x: 0.7121, y: 8.9193), control2: CGPoint(x: 0.9623, y: 8.3801))
        p.addCurve(to: CGPoint(x: 1.3997, y: 5.8757), control1: CGPoint(x: 1.3123, y: 7.1676), control2: CGPoint(x: 1.3997, y: 6.5348))
        p.addCurve(to: CGPoint(x: 1.1312, y: 3.9836), control1: CGPoint(x: 1.3997, y: 5.2165), control2: CGPoint(x: 1.3102, y: 4.5858))
        p.addCurve(to: CGPoint(x: 0.3866, y: 2.36), control1: CGPoint(x: 0.9521, y: 3.3813), control2: CGPoint(x: 0.7039, y: 2.8402))
        p.addCurve(to: CGPoint(x: 0.057, y: 1.1454), control1: CGPoint(x: 0.1099, y: 1.9287), control2: CGPoint(x: 0, y: 1.5238))
        p.addCurve(to: CGPoint(x: 0.6551, y: 0.2482), control1: CGPoint(x: 0.1139, y: 0.767), control2: CGPoint(x: 0.3133, y: 0.4679))
        p.closeSubpath()
        return p
    }

    /// The middle wave. Drawn in a 5.0293 × 18.4265 box, y up.
    static func midWave() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0.6348, y: 0.2482))
        p.addCurve(to: CGPoint(x: 1.6418, y: 0.0651), control1: CGPoint(x: 0.9521, y: 0.061), control2: CGPoint(x: 1.2878, y: 0))
        p.addCurve(to: CGPoint(x: 2.478, y: 0.651), control1: CGPoint(x: 1.9958, y: 0.1302), control2: CGPoint(x: 2.2746, y: 0.3255))
        p.addCurve(to: CGPoint(x: 4.364, y: 4.6244), control1: CGPoint(x: 3.2918, y: 1.8229), control2: CGPoint(x: 3.9205, y: 3.1474))
        p.addCurve(to: CGPoint(x: 5.0293, y: 9.2082), control1: CGPoint(x: 4.8075, y: 6.1015), control2: CGPoint(x: 5.0293, y: 7.6294))
        p.addCurve(to: CGPoint(x: 4.364, y: 13.8041), control1: CGPoint(x: 5.0293, y: 10.7869), control2: CGPoint(x: 4.8075, y: 12.3189))
        p.addCurve(to: CGPoint(x: 2.478, y: 17.7653), control1: CGPoint(x: 3.9205, y: 15.2893), control2: CGPoint(x: 3.2918, y: 16.6097))
        p.addCurve(to: CGPoint(x: 1.6418, y: 18.3573), control1: CGPoint(x: 2.2746, y: 18.0908), control2: CGPoint(x: 1.9958, y: 18.2882))
        p.addCurve(to: CGPoint(x: 0.6348, y: 18.1681), control1: CGPoint(x: 1.2878, y: 18.4265), control2: CGPoint(x: 0.9521, y: 18.3634))
        p.addCurve(to: CGPoint(x: 0.0488, y: 17.2831), control1: CGPoint(x: 0.293, y: 17.9565), control2: CGPoint(x: 0.0977, y: 17.6615))
        p.addCurve(to: CGPoint(x: 0.3418, y: 16.154), control1: CGPoint(x: 0, y: 16.9047), control2: CGPoint(x: 0.0977, y: 16.5283))
        p.addCurve(to: CGPoint(x: 1.8188, y: 12.9191), control1: CGPoint(x: 0.9766, y: 15.1937), control2: CGPoint(x: 1.4689, y: 14.1154))
        p.addCurve(to: CGPoint(x: 2.3438, y: 9.2082), control1: CGPoint(x: 2.1688, y: 11.7228), control2: CGPoint(x: 2.3438, y: 10.4858))
        p.addCurve(to: CGPoint(x: 1.8127, y: 5.5033), control1: CGPoint(x: 2.3438, y: 7.9305), control2: CGPoint(x: 2.1667, y: 6.6956))
        p.addCurve(to: CGPoint(x: 0.3418, y: 2.2746), control1: CGPoint(x: 1.4587, y: 4.3111), control2: CGPoint(x: 0.9684, y: 3.2349))
        p.addCurve(to: CGPoint(x: 0.0488, y: 1.1332), control1: CGPoint(x: 0.0977, y: 1.8921), control2: CGPoint(x: 0, y: 1.5116))
        p.addCurve(to: CGPoint(x: 0.6348, y: 0.2482), control1: CGPoint(x: 0.0977, y: 0.7548), control2: CGPoint(x: 0.293, y: 0.4598))
        p.closeSubpath()
        return p
    }

    /// The outermost wave. Drawn in a 5.9794 × 25.1485 box, y up.
    static func highWave() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0.6449, y: 0.2625))
        p.addCurve(to: CGPoint(x: 1.6581, y: 0.0854), control1: CGPoint(x: 0.9623, y: 0.059), control2: CGPoint(x: 1.3, y: 0))
        p.addCurve(to: CGPoint(x: 2.5126, y: 0.7141), control1: CGPoint(x: 2.0162, y: 0.1709), control2: CGPoint(x: 2.301, y: 0.3805))
        p.addCurve(to: CGPoint(x: 4.3742, y: 4.2847), control1: CGPoint(x: 3.2369, y: 1.829), control2: CGPoint(x: 3.8574, y: 3.0192))
        p.addCurve(to: CGPoint(x: 5.5644, y: 8.2642), control1: CGPoint(x: 4.891, y: 5.5501), control2: CGPoint(x: 5.2877, y: 6.8766))
        p.addCurve(to: CGPoint(x: 5.9794, y: 12.5793), control1: CGPoint(x: 5.8411, y: 9.6517), control2: CGPoint(x: 5.9794, y: 11.0901))
        p.addCurve(to: CGPoint(x: 5.5583, y: 16.8884), control1: CGPoint(x: 5.9794, y: 14.0605), control2: CGPoint(x: 5.839, y: 15.4968))
        p.addCurve(to: CGPoint(x: 4.362, y: 20.874), control1: CGPoint(x: 5.2775, y: 18.28), control2: CGPoint(x: 4.8787, y: 19.6086))
        p.addCurve(to: CGPoint(x: 2.5126, y: 24.4324), control1: CGPoint(x: 3.8452, y: 22.1395), control2: CGPoint(x: 3.2288, y: 23.3256))
        p.addCurve(to: CGPoint(x: 1.6581, y: 25.0671), control1: CGPoint(x: 2.301, y: 24.7742), control2: CGPoint(x: 2.0162, y: 24.9858))
        p.addCurve(to: CGPoint(x: 0.6449, y: 24.884), control1: CGPoint(x: 1.3, y: 25.1485), control2: CGPoint(x: 0.9623, y: 25.0875))
        p.addCurve(to: CGPoint(x: 0.0529, y: 24.0173), control1: CGPoint(x: 0.3031, y: 24.6806), control2: CGPoint(x: 0.1058, y: 24.3917))
        p.addCurve(to: CGPoint(x: 0.3276, y: 22.8943), control1: CGPoint(x: 0, y: 23.643), control2: CGPoint(x: 0.0916, y: 23.2686))
        p.addCurve(to: CGPoint(x: 1.9145, y: 19.7998), control1: CGPoint(x: 0.9379, y: 21.9259), control2: CGPoint(x: 1.4669, y: 20.8944))
        p.addCurve(to: CGPoint(x: 2.946, y: 16.3391), control1: CGPoint(x: 2.3621, y: 18.7052), control2: CGPoint(x: 2.7059, y: 17.5517))
        p.addCurve(to: CGPoint(x: 3.3061, y: 12.5793), control1: CGPoint(x: 3.186, y: 15.1265), control2: CGPoint(x: 3.3061, y: 13.8733))
        p.addCurve(to: CGPoint(x: 2.946, y: 8.8196), control1: CGPoint(x: 3.3061, y: 11.2854), control2: CGPoint(x: 3.186, y: 10.0321))
        p.addCurve(to: CGPoint(x: 1.9145, y: 5.3528), control1: CGPoint(x: 2.7059, y: 7.607), control2: CGPoint(x: 2.3621, y: 6.4514))
        p.addCurve(to: CGPoint(x: 0.3276, y: 2.2644), control1: CGPoint(x: 1.4669, y: 4.2542), control2: CGPoint(x: 0.9379, y: 3.2247))
        p.addCurve(to: CGPoint(x: 0.0529, y: 1.1475), control1: CGPoint(x: 0.0916, y: 1.8982), control2: CGPoint(x: 0, y: 1.5259))
        p.addCurve(to: CGPoint(x: 0.6449, y: 0.2625), control1: CGPoint(x: 0.1058, y: 0.769), control2: CGPoint(x: 0.3031, y: 0.474))
        p.closeSubpath()
        return p
    }
}
