import SwiftUI

/// A centered message with up to two actions, used for every state that has no grid.
struct MessageScreen: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var secondActionTitle: String? = nil
    var secondAction: (() -> Void)? = nil

    var body: some View {
        FittingScreen { content }
    }

    private var content: some View {
        VStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 44))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(title)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 8)
            }
            if let secondActionTitle, let secondAction {
                Button(secondActionTitle, action: secondAction)
            }
        }
        .padding(32)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A screen that scrolls only when its content is taller than the iPhone, as at the largest text sizes.
struct FittingScreen<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
                .scrollIndicatorsFlash(onAppear: true)
        }
    }
}
