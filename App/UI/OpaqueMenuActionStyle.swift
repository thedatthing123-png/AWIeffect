import SwiftUI

struct OpaqueMenuActionStyle: PrimitiveButtonStyle {
    let dismiss: () -> Void
    func makeBody(configuration: Configuration) -> some View {
        Button { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { configuration.trigger() } } label: {
            configuration.label
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(Theme.stage.opacity(0.26), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
