import SwiftUI

struct StatePlaceholder: View {
    let title: String
    let symbol: String
    let description: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var secondaryActionTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil
    var secondaryIdentifier: String? = nil
    var identifier: String? = nil

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
                .accessibilityIdentifier(identifier ?? "state.placeholder")
        } description: {
            Text(description)
        } actions: {
            if actionTitle != nil || secondaryActionTitle != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        actionButtons
                    }
                    VStack(spacing: 10) {
                        actionButtons
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        if let actionTitle, let action {
            Button(actionTitle, action: action)
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier(identifier.map { $0 + ".action" } ?? "state.action")
        }
        if let secondaryActionTitle, let secondaryAction {
            Button(secondaryActionTitle, action: secondaryAction)
                .buttonStyle(.glass)
                .accessibilityIdentifier(
                    secondaryIdentifier ?? (identifier.map { $0 + ".secondaryAction" } ?? "state.secondaryAction")
                )
        }
    }
}
