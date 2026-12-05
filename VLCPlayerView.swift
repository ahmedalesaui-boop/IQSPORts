import SwiftUI
import MobileVLCKit

struct VLCPlayerView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        context.coordinator.attach(to: view, url: url)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.attach(to: uiView, url: url)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private let player = VLCMediaPlayer()
        private var currentURL: URL?

        func attach(to view: UIView, url: URL) {
            player.drawable = view
            guard currentURL != url else { return }
            currentURL = url
            player.stop()
            player.media = VLCMedia(url: url)
            player.play()
        }

        deinit { player.stop() }
    }
}
