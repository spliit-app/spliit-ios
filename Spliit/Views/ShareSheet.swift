import SwiftUI
import UIKit

/// The system share sheet, for something that only exists once work has finished.
///
/// `ShareLink` wants its item up front, which suits a link and not a file the server is still
/// writing: fetching inside it would leave a share sheet that silently stays empty when the
/// request fails. Fetching first, and presenting this, lets a failure be said out loud.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
