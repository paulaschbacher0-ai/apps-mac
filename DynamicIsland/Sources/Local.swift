import SwiftUI

/// Équivalent de @State, qui est devenu une macro fournie seulement avec Xcode complet.
@propertyWrapper
struct Local<Value>: DynamicProperty {
    private final class Box: ObservableObject {
        @Published var value: Value
        init(_ v: Value) { value = v }
    }
    @StateObject private var box: Box
    init(wrappedValue: Value) { _box = StateObject(wrappedValue: Box(wrappedValue)) }
    var wrappedValue: Value {
        get { box.value }
        nonmutating set { box.value = newValue }
    }
}
