import SwiftUI

/// 同じ種類のページが重なったときも、どこから開いたかで復元先を区別する。
struct NavigationScope: Hashable {
    private struct Component: Hashable {
        let name: String
        let id: AnyHashable?
    }

    private var components: [Component] = []

    func child(_ name: String, id: AnyHashable? = nil) -> Self {
        var result = self
        result.components.append(Component(name: name, id: id))
        return result
    }

    func contains(_ scope: Self) -> Bool { scope.components.starts(with: components) }
}

/// シーン単位の画面復元。ふだんは表示側が値を持ち、画面を作り直すときだけ値を写し取る。
@MainActor
final class NavigationMemory {
    final class Slot {
        var value: Any?
        fileprivate var isRegistered = false
    }

    private struct Key: Hashable {
        let scope: NavigationScope
        let name: String
    }

    private struct Registration {
        weak var slot: Slot?
    }

    private var values: [Key: Registration] = [:]
    private var pending: [Key: Any] = [:]
    private var nextSweep = 64

    func register(_ slot: Slot, value: Any, scope: NavigationScope, name: String) {
        guard !slot.isRegistered else { return }
        let key = Key(scope: scope, name: name)
        slot.isRegistered = true
        slot.value = pending.removeValue(forKey: key) ?? value
        values[key] = Registration(slot: slot)

        // 閉じた画面の値は弱参照で解放される。空になった登録も、ときどきまとめて片づける。
        if values.count >= nextSweep {
            values = values.filter { $0.value.slot != nil }
            nextSweep = max(64, values.count * 2)
        }
    }

    /// 戻る操作で閉じた画面の下は、復元待ちの値も残さない。
    func discard(_ scope: NavigationScope) {
        for key in values.keys.filter({ scope.contains($0.scope) }) { values.removeValue(forKey: key) }
        for key in pending.keys.filter({ scope.contains($0.scope) }) { pending.removeValue(forKey: key) }
    }

    /// まだ開いていないタブの復元待ちは、続けてスリープした場合も引き継ぐ。
    func beginRestore() {
        for (key, registration) in values {
            if let value = registration.slot?.value { pending[key] = value }
        }
        values.removeAll()
        nextSweep = 64
    }
}

extension EnvironmentValues {
    @Entry var navigationMemory: NavigationMemory? = nil
    @Entry var navigationScope = NavigationScope()
}

extension View {
    func navigationScope(_ name: String, id: AnyHashable? = nil) -> some View {
        modifier(NavigationScopeModifier(name: name, id: id))
    }
}

private struct NavigationScopeModifier: ViewModifier {
    let name: String
    let id: AnyHashable?
    @Environment(\.navigationScope) private var scope

    func body(content: Content) -> some View {
        content.environment(\.navigationScope, scope.child(name, id: id))
    }
}

/// SwiftUI の画面に属する状態。長いスリープから画面を作り直すときは、元の値から始める。
@MainActor
@propertyWrapper
struct Remembered<Value: Equatable>: @MainActor DynamicProperty {
    private struct Stored {
        let slot = NavigationMemory.Slot()
        var raw: Value
        private var hasChanged = false

        init(raw: Value) { self.raw = raw }

        var value: Value {
            get { hasChanged ? raw : (slot.value as? Value ?? raw) }
            set {
                guard value != newValue else { return }
                // 復元値から初期値に戻した場合も、SwiftUI に状態の変化を伝える。
                hasChanged = true
                raw = newValue
                slot.value = newValue as Any
            }
        }
    }

    private let name: String
    @Environment(\.navigationMemory) private var memory
    @Environment(\.navigationScope) private var scope
    @State private var stored: Stored

    init(wrappedValue: Value, _ name: String) {
        _stored = State(initialValue: Stored(raw: wrappedValue))
        self.name = name
    }

    func update() {
        memory?.register(stored.slot, value: stored.raw as Any, scope: scope, name: name)
    }

    var wrappedValue: Value {
        get { stored.value }
        nonmutating set { stored.value = newValue }
    }

    var projectedValue: Binding<Value> { $stored.value }
}

extension View {
    func scopedDestination<Item: Hashable, Destination: View>(
        item: Binding<Item?>, _ name: String, identity: @escaping (Item) -> AnyHashable = { AnyHashable($0) },
        @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        modifier(ScopedItemDestination(item: item, name: name, identity: identity, destination: destination))
    }

    func scopedDestination<Destination: View>(
        isPresented: Binding<Bool>, _ name: String, @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        modifier(ScopedFlagDestination(isPresented: isPresented, name: name, destination: destination))
    }
}

private struct ScopedItemDestination<Item: Hashable, Destination: View>: ViewModifier {
    @Binding var item: Item?
    let name: String
    let identity: (Item) -> AnyHashable
    let destination: (Item) -> Destination
    @Environment(\.navigationScope) private var scope
    @Environment(\.navigationMemory) private var memory

    func body(content: Content) -> some View {
        content.navigationDestination(item: $item) { value in
            destination(value).navigationScope(name, id: identity(value))
        }
        .onChange(of: item.map(identity)) { previous, _ in
            if let previous { memory?.discard(scope.child(name, id: previous)) }
        }
    }
}

private struct ScopedFlagDestination<Destination: View>: ViewModifier {
    @Binding var isPresented: Bool
    let name: String
    let destination: () -> Destination
    @Environment(\.navigationScope) private var scope
    @Environment(\.navigationMemory) private var memory

    func body(content: Content) -> some View {
        content.navigationDestination(isPresented: $isPresented) {
            destination().navigationScope(name)
        }
        .onChange(of: isPresented) { _, presented in
            if !presented { memory?.discard(scope.child(name)) }
        }
    }
}
