import Observation
import SwiftUI
import UIKit

/// The last change to Favorites, Hidden or a collection, offered back for a few seconds. It lives in
/// memory only.
@MainActor
@Observable
final class UndoCenter {
    struct Offer: Identifiable {
        let id = UUID()
        let message: String
        let undo: @MainActor () -> Void
    }

    private(set) var offer: Offer?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    func show(_ message: String, undo: @escaping @MainActor () -> Void) {
        let offer = Offer(message: message, undo: undo)
        self.offer = offer
        AccessibilityNotification.Announcement(message).post()
        expiry?.cancel()
        expiry = Task { [weak self] in
            // Reaching the button takes longer with VoiceOver.
            try? await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning ? 20 : 5))
            if !Task.isCancelled, self?.offer?.id == offer.id {
                self?.offer = nil
            }
        }
    }

    func undo() {
        let offer = offer
        dismiss()
        offer?.undo()
    }

    func dismiss() {
        expiry?.cancel()
        offer = nil
    }
}

/// Shows the undo offer above the bottom edge of a screen.
private struct UndoToast: View {
    let center: UndoCenter

    var body: some View {
        ZStack {
            if let offer = center.offer {
                HStack(spacing: 16) {
                    Text(offer.message)
                        .font(.subheadline)
                    Button("Undo") { center.undo() }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, 20)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                .padding(.horizontal, 16)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: center.offer?.id)
    }
}

extension View {
    func undoToast(_ center: UndoCenter, bottomPadding: CGFloat = 12) -> some View {
        overlay(alignment: .bottom) {
            UndoToast(center: center)
                .padding(.bottom, bottomPadding)
        }
    }
}
