import SwiftUI

/// 長く眠ったあとに画面全体を作り直したとき（`RootView` の `reloadAfter`）、最後に開いていたページへ戻すための覚え書き。
/// 選んでいたタブ・タブごとに重ねたページ・開いていたプレイヤーなどを、`@Remembered` で覚えておく。
///
/// - ふだんは、`@Remembered` は `@State` と同じ。値を変えるたびに、ここにも書き写しておく
/// - 作り直す直前に `beginRestore()` で、書き写した値を「戻す分」として取っておく
/// - 作り直した画面は、最初に値を読むときだけ「戻す分」を使う（1回使った値は消す）。開いていなかったタブも、
///   あとで開いたときに元のページへ戻る
///
/// 同じ種類のページが重なっても取り違えないよう、ページを重ねるときは `navigationScope(_:)` で場所の名前を足していく
@MainActor
final class NavigationMemory {
    static let shared = NavigationMemory()

    private var values: [String: Any] = [:]
    private var pending: [String: Any] = [:]

    func write(_ value: Any, for key: String) {
        values[key] = value
    }

    /// 戻す分があれば取り出す（1回だけ）
    func take(_ key: String) -> Any? {
        pending.removeValue(forKey: key)
    }

    /// 画面を作り直す直前に呼ぶ
    func beginRestore() {
        pending = values
        values = [:]
    }
}

extension EnvironmentValues {
    /// 今いるページの場所（タブの名前と、そこから重ねたページの名前をつないだもの）
    @Entry var navigationScope = ""
}

extension View {
    /// ここから下を、今の場所に name を足した場所にする（タブの中身・重ねて開くページに付ける）
    func navigationScope(_ name: String) -> some View {
        modifier(NavigationScopeModifier(name: name))
    }
}

private struct NavigationScopeModifier: ViewModifier {
    let name: String
    @Environment(\.navigationScope) private var scope

    func body(content: Content) -> some View {
        content.environment(\.navigationScope, scope + "/" + name)
    }
}

/// 長く眠ったあとに作り直しても、元の値に戻る `@State`（`NavigationMemory`）。
/// 開いているページ・選んでいるタブなど、作り直したときに戻したい値だけに使う
@MainActor
@propertyWrapper
struct Remembered<Value>: @MainActor DynamicProperty {
    /// 書き写す先の名前と、作り直す前の値（`update()` の中で `@State` を変えても残らないので、参照の入れ物に持つ）
    private final class Box {
        var key: String?
        var restored: Value?
    }

    /// 値。`$stored.value` で読み書きする（読むときは作り直す前の値を先に、変えたら `NavigationMemory` へ書き写す）
    private struct Stored {
        let box = Box()
        var raw: Value
        var value: Value {
            get { box.restored ?? raw }
            set {
                box.restored = nil
                raw = newValue
                guard let key = box.key else { return }
                MainActor.assumeIsolated { NavigationMemory.shared.write(newValue, for: key) }
            }
        }
    }

    private let name: String
    @Environment(\.navigationScope) private var scope
    // 値は SwiftUI の `@State` に持ち、`$` もそこから作る（変えたときに、開く先・読んでいる画面がふつうに描き直される）
    @State private var stored: Stored

    init(wrappedValue: Value, _ name: String) {
        _stored = State(initialValue: Stored(raw: wrappedValue))
        self.name = name
    }

    /// 画面を描く前に呼ばれる。初めてのときだけ、書き写す先の名前を決め、作り直す前の値があれば戻す
    func update() {
        let box = stored.box
        guard box.key == nil else { return }
        let key = scope + "/" + name
        box.key = key
        box.restored = NavigationMemory.shared.take(key) as? Value
        NavigationMemory.shared.write(stored.value, for: key)
    }

    var wrappedValue: Value {
        get { stored.value }
        nonmutating set { stored.value = newValue }
    }

    var projectedValue: Binding<Value> { $stored.value }
}

extension View {
    /// `navigationDestination(item:)` と同じ。開いたページの場所を、今の場所に name と開いたものを足したものにする
    func scopedDestination<Item: Hashable, Destination: View>(
        item: Binding<Item?>, _ name: String, @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        modifier(ScopedItemDestination(item: item, name: name, destination: destination))
    }

    /// `navigationDestination(isPresented:)` と同じ。開いたページの場所を、今の場所に name を足したものにする
    func scopedDestination<Destination: View>(
        isPresented: Binding<Bool>, _ name: String, @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        modifier(ScopedFlagDestination(isPresented: isPresented, name: name, destination: destination))
    }
}

private struct ScopedItemDestination<Item: Hashable, Destination: View>: ViewModifier {
    @Binding var item: Item?
    let name: String
    let destination: (Item) -> Destination
    @Environment(\.navigationScope) private var scope

    func body(content: Content) -> some View {
        content.navigationDestination(item: $item) { value in
            destination(value).environment(\.navigationScope, "\(scope)/\(name):\(value)")
        }
    }
}

private struct ScopedFlagDestination<Destination: View>: ViewModifier {
    @Binding var isPresented: Bool
    let name: String
    let destination: () -> Destination
    @Environment(\.navigationScope) private var scope

    func body(content: Content) -> some View {
        content.navigationDestination(isPresented: $isPresented) {
            destination().environment(\.navigationScope, "\(scope)/\(name)")
        }
    }
}
