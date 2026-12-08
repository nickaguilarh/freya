import SwiftUI

/// Shared chrome for one integration: icon, title, optional enable toggle and the body content.
struct IntegrationCard<Content: View>: View {
    let symbol: String
    let title: String
    var isEnabled: Binding<Bool>?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Color.accentColor.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(Color.accentColor)
                Text(title).font(.system(size: 14, weight: .bold))
                Spacer()
                if let isEnabled {
                    Toggle("Enabled", isOn: isEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.08)))
    }
}
