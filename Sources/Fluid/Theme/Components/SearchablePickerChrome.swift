import SwiftUI

struct SearchablePickerControlChrome: ViewModifier {
    static let horizontalPadding: CGFloat = 12
    @Environment(\.theme) private var theme
    let width: CGFloat?
    let height: CGFloat?

    func body(content: Content) -> some View {
        content
            .frame(width: self.width, alignment: .leading)
            .frame(maxWidth: self.width == nil ? .infinity : nil, alignment: .leading)
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.vertical, self.height == nil ? 9 : 0)
            .frame(height: self.height)
            .fluidDropdownSurface()
    }
}

extension View {
    func searchablePickerControlChrome(
        width: CGFloat? = nil,
        height: CGFloat? = nil
    ) -> some View {
        modifier(SearchablePickerControlChrome(
            width: width,
            height: height
        ))
    }
}
