import SwiftUI
import UIKit

/// The edited photo alone on black: pinch or double-tap to zoom, press and hold for the picture as the
/// camera made it, let go for the edit again. It opens with the preview and swaps in a large render.
struct PhotoFullScreen: View {
    struct Pair {
        let before: UIImage
        let after: UIImage
    }

    let title: String
    let load: () async -> Pair?
    @State private var pair: Pair
    @State private var holding = false
    @State private var loading = true
    @Environment(\.dismiss) private var dismiss

    init(title: String, preview: Pair, load: @escaping () async -> Pair?) {
        self.title = title
        self.load = load
        _pair = State(initialValue: preview)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ZoomPhoto(image: holding ? pair.before : pair.after) { holding = $0 }
                .ignoresSafeArea()
                .accessibilityElement()
                .accessibilityIdentifier("Full screen photo")
                .accessibilityLabel(holding ? "Before" : "After, hold to see before")
        }
        .overlay(alignment: .top) {
            Text(holding ? "Before" : "After")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 24)
                .background(.black.opacity(0.55), in: Capsule())
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 10) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(.black.opacity(0.55), in: Capsule())
                ProgressView().tint(.white).opacity(loading ? 1 : 0)
                Spacer(minLength: 0)
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 16)
        }
        .statusBarHidden()
        .sensoryFeedback(.selection, trigger: holding)
        .task {
            if let large = await load() { pair = large }
            loading = false
        }
    }
}

/// UIKit's own zooming, with a press that reports down and up.
private struct ZoomPhoto: UIViewRepresentable {
    let image: UIImage
    let onHold: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ZoomScroll {
        let view = ZoomScroll()
        let c = context.coordinator
        view.delegate = c
        c.view = view
        c.onHold = onHold
        let hold = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.hold(_:)))
        hold.minimumPressDuration = 0.15
        view.addGestureRecognizer(hold)
        let twice = UITapGestureRecognizer(target: c, action: #selector(Coordinator.twice(_:)))
        twice.numberOfTapsRequired = 2
        view.addGestureRecognizer(twice)
        view.show(image)
        return view
    }

    func updateUIView(_ view: ZoomScroll, context: Context) {
        context.coordinator.onHold = onHold
        view.show(image)
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var view: ZoomScroll?
        var onHold: (Bool) -> Void = { _ in }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { view?.picture }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { view?.center() }

        @objc func hold(_ press: UILongPressGestureRecognizer) {
            switch press.state {
            case .began: onHold(true)
            case .ended, .cancelled, .failed: onHold(false)
            default: break
            }
        }

        @objc func twice(_ tap: UITapGestureRecognizer) {
            guard let view else { return }
            if view.zoomScale > 1.01 { view.setZoomScale(1, animated: true); return }
            let p = tap.location(in: view.picture)
            let size = CGSize(width: view.bounds.width / 3, height: view.bounds.height / 3)
            view.zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }
}

private final class ZoomScroll: UIScrollView {
    let picture = UIImageView()
    private var laidOut = CGSize.zero
    private var shape: CGFloat = 0

    init() {
        super.init(frame: .zero)
        minimumZoomScale = 1
        maximumZoomScale = 8
        bouncesZoom = true
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .clear
        addSubview(picture)
    }

    required init?(coder: NSCoder) { nil }

    /// Same shape (before, after, the large render): only the pixels change, zoom and place stay.
    func show(_ image: UIImage) {
        guard picture.image !== image else { return }
        picture.image = image
        let new = image.size.height > 0 ? image.size.width / image.size.height : 1
        if abs(new - shape) > 0.01 {
            shape = new
            laidOut = .zero
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOut, shape > 0, bounds.width > 0, bounds.height > 0 else { return }
        laidOut = bounds.size
        zoomScale = 1
        let wide = min(bounds.width, bounds.height * shape)
        picture.frame = CGRect(x: 0, y: 0, width: wide, height: wide / shape)
        contentSize = picture.frame.size
        center()
    }

    func center() {
        picture.center = CGPoint(x: max(contentSize.width, bounds.width) / 2, y: max(contentSize.height, bounds.height) / 2)
    }
}

/// The system share sheet for files that are ready.
struct ShareFiles: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
