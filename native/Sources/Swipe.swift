#if os(iOS)
import SwiftUI
import AVFoundation
import MediaPlayer
import UIKit

/// Drag up or down: left half changes brightness, right half changes volume.
struct SwipeLevels: ViewModifier {
    let locked: Bool
    @State private var start: CGFloat?
    @State private var label = ""
    @State private var volume = MPVolumeView(frame: .zero)

    func body(content: Content) -> some View {
        GeometryReader { geo in
            content
                .simultaneousGesture(
                    DragGesture(minimumDistance: 24)
                        .onChanged { drag in
                            guard !locked, abs(drag.translation.height) > abs(drag.translation.width) else { return }
                            let left = drag.startLocation.x < geo.size.width / 2
                            let slider = volume.subviews.compactMap { $0 as? UISlider }.first
                            if start == nil {
                                start = left ? UIScreen.main.brightness : CGFloat(AVAudioSession.sharedInstance().outputVolume)
                            }
                            let value = min(max((start ?? 0) - drag.translation.height / max(geo.size.height, 1), 0), 1)
                            if left { UIScreen.main.brightness = value } else { slider?.value = Float(value) }
                            label = (left ? "☀︎ " : "🔊 ") + "\(Int(value * 100))%"
                        }
                        .onEnded { _ in start = nil; label = "" }
                )
                .overlay {
                    if !label.isEmpty {
                        Text(label).font(.headline.monospacedDigit()).padding(14).glass(Capsule())
                    }
                }
        }
        .background(VolumeHost(view: volume).frame(width: 1, height: 1).opacity(0.01))
    }
}

private struct VolumeHost: UIViewRepresentable {
    let view: MPVolumeView
    func makeUIView(context: Context) -> MPVolumeView { view }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
#endif
