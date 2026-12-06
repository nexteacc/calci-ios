import SwiftUI

struct CalciLaunchAnimation: View {
    static let duration: Duration = .milliseconds(1420)

    @State private var start = Date.now

    var body: some View {
        TimelineView(.animation) { timeline in
            CalciLaunchArtwork(seconds: timeline.date.timeIntervalSince(start))
        }
        .accessibilityHidden(true)
    }
}

struct CalciLaunchArtwork: View {
    @Environment(\.colorScheme) private var colorScheme
    let seconds: Double

    var body: some View {
        CalciLaunchMark(pose: LaunchPose.at(seconds))
            .fill(
                LinearGradient(
                    colors: [Color(red: 246 / 255, green: 97 / 255, blue: 33 / 255),
                             Color(red: 232 / 255, green: 82 / 255, blue: 17 / 255)],
                    startPoint: .top, endPoint: .bottom
                ),
                style: FillStyle(eoFill: true)
            )
            .frame(width: 110, height: 97.5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                (colorScheme == .dark ? Color.black : Color.white).ignoresSafeArea()
            }
    }
}

private struct CalciLaunchMark: Shape {
    let pose: LaunchPose

    func path(in rect: CGRect) -> Path {
        func bend(_ x: Double, _ y: Double) -> CGPoint {
            let distanceFromBase = 1 - y / 490
            let tipWeight = distanceFromBase * distanceFromBase
            return CGPoint(x: x + pose.lean * tipWeight, y: y + pose.lift * tipWeight)
        }

        var path = Path()
        path.move(to: bend(319, 0))
        path.addCurve(to: bend(344, 26), control1: bend(342, 0), control2: bend(351, 9))
        path.addCurve(to: bend(347, 112), control1: bend(331, 61), control2: bend(326, 88))
        path.addCurve(to: bend(409, 125), control1: bend(367, 135), control2: bend(386, 143))
        path.addCurve(to: bend(465, 91), control1: bend(436, 101), control2: bend(451, 90))
        path.addCurve(to: bend(474, 125), control1: bend(482, 92), control2: bend(473, 105))
        path.addCurve(to: bend(514, 210), control1: bend(475, 153), control2: bend(487, 176))
        path.addCurve(to: bend(553, 310), control1: bend(540, 243), control2: bend(553, 275))
        path.addCurve(to: bend(279, 490), control1: bend(553, 428), control2: bend(426, 490))
        path.addCurve(to: bend(0, 310), control1: bend(133, 490), control2: bend(0, 429))
        path.addCurve(to: bend(43, 186), control1: bend(0, 261), control2: bend(18, 220))
        path.addCurve(to: bend(92, 101), control1: bend(68, 153), control2: bend(92, 130))
        path.addCurve(to: bend(100, 82), control1: bend(92, 94), control2: bend(88, 83))
        path.addCurve(to: bend(159, 134), control1: bend(126, 80), control2: bend(149, 108))
        path.addCurve(to: bend(177, 131), control1: bend(164, 146), control2: bend(171, 148))
        path.addCurve(to: bend(319, 0), control1: bend(206, 51), control2: bend(255, 0))
        path.closeSubpath()

        for (index, height) in pose.bars.enumerated() {
            let centerX = 277 + Double(index - 2) * 74
            let centerY = index == 2 ? 293.0 : 299.0
            let bar = CGRect(x: centerX - 23.5, y: centerY - height / 2, width: 47, height: height)
            path.addRoundedRect(in: bar, cornerSize: CGSize(width: 23.5, height: 23.5))
        }

        return path.applying(CGAffineTransform(
            a: rect.width / 553, b: 0, c: 0, d: rect.height / 490, tx: rect.minX, ty: rect.minY
        ))
    }
}

private struct LaunchPose {
    let time: Double
    let lean: Double
    let lift: Double
    let bars: [Double]

    private static let keyframes = [
        Self(time: 0.00, lean: -9, lift: 21, bars: [73, 121, 158, 126, 70]),
        Self(time: 0.17, lean: -18, lift: 1, bars: [80, 142, 229, 129, 73]),
        Self(time: 0.35, lean: -7, lift: -27, bars: [93, 173, 184, 153, 84]),
        Self(time: 0.54, lean: 19, lift: -15, bars: [99, 142, 240, 171, 91]),
        Self(time: 0.73, lean: 12, lift: 3, bars: [87, 171, 185, 180, 99]),
        Self(time: 0.92, lean: -13, lift: -15, bars: [94, 149, 245, 156, 87]),
        Self(time: 1.10, lean: -5, lift: -6, bars: [88, 159, 222, 165, 91]),
        Self(time: 1.27, lean: 0, lift: 0, bars: [86, 161, 248, 161, 86]),
    ]

    static func ease(_ fraction: Double) -> Double {
        let t = min(1, max(0, fraction))
        return t * t * (3 - 2 * t)
    }

    static func at(_ time: Double) -> Self {
        guard let next = keyframes.firstIndex(where: { $0.time > time }) else {
            return keyframes[keyframes.count - 1]
        }
        guard next > 0 else { return keyframes[0] }
        let start = keyframes[next - 1]
        let end = keyframes[next]
        let progress = ease((time - start.time) / (end.time - start.time))

        func mix(_ lower: Double, _ upper: Double) -> Double {
            lower + (upper - lower) * progress
        }

        return Self(time: time, lean: mix(start.lean, end.lean), lift: mix(start.lift, end.lift),
                    bars: zip(start.bars, end.bars).map { mix($0, $1) })
    }
}
