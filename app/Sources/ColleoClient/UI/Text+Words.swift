import ColleoCore
import SwiftUI

// Every plain `Text(value)`, button, tooltip and spoken label in the app goes through the person's language here.
// SwiftUI has generic versions of these; Swift prefers the ones below because they take a String exactly.
// What people and models wrote themselves uses `Text(verbatim:)` and is never looked up.

public extension Text {
    init(_ value: String) { self.init(verbatim: tr(value)) }
}

public extension Button where Label == Text {
    init(_ title: String, action: @escaping @MainActor () -> Void) { self.init(action: action) { Text(title) } }
    init(_ title: String, role: ButtonRole?, action: @escaping @MainActor () -> Void) { self.init(role: role, action: action) { Text(title) } }
}

public extension Label where Title == Text, Icon == Image {
    init(_ title: String, systemImage: String) { self.init { Text(title) } icon: { Image(systemName: systemImage) } }
}

public extension Toggle where Label == Text {
    init(_ title: String, isOn: Binding<Bool>) { self.init(isOn: isOn) { Text(title) } }
}

public extension Menu where Label == Text {
    init(_ title: String, @ViewBuilder content: () -> Content) { self.init(content: content) { Text(title) } }
}

public extension Picker where Label == Text {
    init(_ title: String, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content) { self.init(selection: selection, content: content) { Text(title) } }
}

public extension Section where Parent == Text, Content: View, Footer == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) { self.init(content: content) { Text(title) } }
}

public extension TextField where Label == Text {
    init(_ title: String, text: Binding<String>) { self.init(text: text, prompt: nil) { Text(title) } }
    init(_ title: String, text: Binding<String>, axis: Axis) { self.init(text: text, prompt: nil, axis: axis) { Text(title) } }
}

public extension SecureField where Label == Text {
    init(_ title: String, text: Binding<String>) { self.init(text: text, prompt: nil) { Text(title) } }
}

public extension View {
    func help(_ text: String) -> some View { help(Text(text)) }
    func accessibilityLabel(_ text: String) -> some View { accessibilityLabel(Text(text)) }
    func accessibilityHint(_ text: String) -> some View { accessibilityHint(Text(text)) }
    func accessibilityValue(_ text: String) -> some View { accessibilityValue(Text(text)) }
}

public extension View {
    /// For what is drawn at exact places on the screen or moves between them: never mirrored in Arabic, Hebrew or Persian.
    func exactPlaces() -> some View { environment(\.layoutDirection, .leftToRight) }
}
