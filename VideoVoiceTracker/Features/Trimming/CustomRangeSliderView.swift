import SwiftUI
import AVFoundation

// MARK: - CustomRangeSliderView

/// A dual-handle video-trimmer range slider with an integrated thumbnail strip.
///
/// ## Gesture Design
/// A single `DragGesture` on the track container determines which handle was
/// grabbed by comparing the initial touch position to each handle's pixel position.
/// This eliminates `simultaneousGesture` conflicts that occur when two handles
/// are close together — a common failure mode in dual-handle implementations.
///
/// ## Drag Math
/// `DragGesture.translation` is **cumulative from gesture start**, not delta from
/// the previous frame.  Therefore offsets are calculated from the fraction captured
/// at gesture start (`*FractionAtGestureStart`), not from the current fraction.
/// Failing to do so causes the handle to "jump" on rapid swipes.
struct CustomRangeSliderView: View {

    // MARK: - Bindings

    @Binding var startFraction: Double   // [0, 1] — left handle
    @Binding var endFraction:   Double   // [0, 1] — right handle

    /// Fractions captured at gesture start — supplied by the ViewModel.
    var startFractionAtGestureStart: Double
    var endFractionAtGestureStart:   Double

    /// Called once on the first DragGesture.onChange frame so the ViewModel can
    /// snapshot both fractions before any delta is applied.
    var onGestureStart: () -> Void

    // MARK: - Data

    let thumbnails:     [Int: CGImage]
    let thumbnailCount: Int
    let duration:       CMTime

    // MARK: - Constants

    private let handleWidth:  CGFloat = 14
    private let trackHeight:  CGFloat = 56
    private let minimumSpan:  Double  = 0.01    // 1% prevents zero-duration trim
    private let cornerRadius: CGFloat = 8

    // MARK: - Internal gesture state

    @State private var activeHandle: HandleSide?

    private enum HandleSide { case left, right }

    // MARK: - Body

    var body: some View {
        GeometryReader { geometry in
            // `trackWidth` is the span over which fractions [0,1] map to pixels.
            // Subtract one handleWidth so handle centres stay within bounds.
            let trackWidth = geometry.size.width - handleWidth

            ZStack(alignment: .leading) {
                thumbnailStrip
                    .frame(height: trackHeight)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))

                dimOverlay(trackWidth: trackWidth)
                    .allowsHitTesting(false)

                selectionBorder(trackWidth: trackWidth)
                    .allowsHitTesting(false)

                leftHandle(trackWidth: trackWidth)
                rightHandle(trackWidth: trackWidth)
            }
            .gesture(dragGesture(trackWidth: trackWidth))
        }
        .frame(height: trackHeight)
    }

    // MARK: - Sub-views

    private var thumbnailStrip: some View {
        HStack(spacing: 0) {
            ForEach(0..<thumbnailCount, id: \.self) { index in
                Group {
                    if let cgImage = thumbnails[index] {
                        Image(cgImage, scale: 1.0, label: Text("Frame \(index)"))
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle()
                            .fill(Color.gray.opacity(0.25))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: trackHeight)
                .clipped()
                .animation(.easeIn(duration: 0.15), value: thumbnails[index] != nil)
            }
        }
    }

    private func dimOverlay(trackWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            Color.black.opacity(0.50)
                .frame(width: max(0, CGFloat(startFraction) * trackWidth + handleWidth / 2))

            Color.clear
                .frame(width: max(0, CGFloat(endFraction - startFraction) * trackWidth))

            Color.black.opacity(0.50)
        }
        .frame(height: trackHeight)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }

    private func selectionBorder(trackWidth: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .stroke(Color.accentColor, lineWidth: 2)
            .frame(
                width:  max(0, CGFloat(endFraction - startFraction) * trackWidth + handleWidth),
                height: trackHeight
            )
            .offset(x: CGFloat(startFraction) * trackWidth)
    }

    private func leftHandle(trackWidth: CGFloat) -> some View {
        handleShape
            .offset(x: CGFloat(startFraction) * trackWidth)
    }

    private func rightHandle(trackWidth: CGFloat) -> some View {
        handleShape
            .offset(x: CGFloat(endFraction) * trackWidth)
    }

    private var handleShape: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.white)
            .frame(width: handleWidth, height: trackHeight + 8)
            .shadow(color: .black.opacity(0.25), radius: 3, y: 2)
            .overlay {
                VStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule()
                            .fill(Color.gray.opacity(0.5))
                            .frame(width: 2, height: 10)
                    }
                }
            }
            // Expand the hit area to 44 pt (HIG minimum) without enlarging the visual
            .contentShape(Rectangle().inset(by: -15))
    }

    // MARK: - Gesture

    private func dragGesture(trackWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if activeHandle == nil {
                    onGestureStart()
                    // Determine handle ownership from the *initial* touch location.
                    let x      = value.startLocation.x
                    let leftX  = CGFloat(startFractionAtGestureStart) * trackWidth + handleWidth / 2
                    let rightX = CGFloat(endFractionAtGestureStart)   * trackWidth + handleWidth / 2
                    activeHandle = abs(x - leftX) <= abs(x - rightX) ? .left : .right
                }

                let dx = value.translation.width

                switch activeHandle {
                case .left:
                    // pixel offset → fraction, clamped so left never meets right
                    let raw = (CGFloat(startFractionAtGestureStart) * trackWidth + dx) / trackWidth
                    startFraction = max(0.0, min(Double(raw), endFraction - minimumSpan))

                case .right:
                    let raw = (CGFloat(endFractionAtGestureStart) * trackWidth + dx) / trackWidth
                    endFraction = min(1.0, max(Double(raw), startFraction + minimumSpan))

                case .none:
                    break
                }
            }
            .onEnded { _ in
                activeHandle = nil
            }
    }
}
