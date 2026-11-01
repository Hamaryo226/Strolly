import SwiftUI

/// 画面の先頭に置く大きい見出し（ホームなど）。中身と一緒に送られて、上のバーには残らない
struct PageHeading: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.largeTitle.bold())
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// 上のバーに画面名を出さない（送っても小さい見出しが出てこない）。
    /// 画面名（navigationTitle）は戻るボタンの名前と VoiceOver のために残す。バーのボタンはそのまま上に残る
    func hidesBarTitle() -> some View {
        navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                }
            }
    }
}
