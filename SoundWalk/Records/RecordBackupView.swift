import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// 設定の「バックアップ」。全部の記録をファイルに書き出す・ファイルから読み戻す
struct RecordBackupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.modelContext) private var modelContext
    @State private var isWorking = false
    @State private var exported: RecordBackup.Export?
    @State private var shareRequest: RecordBackup.Export?
    @State private var showsImporter = false
    @State private var resultText: String?

    var body: some View {
        List {
            Section {
                Button {
                    Task { await export() }
                } label: {
                    SettingLabel("バックアップを作る", symbol: "externaldrive.badge.plus", tint: .blue)
                }
                .disabled(isWorking)
                if let exported {
                    Button { shareRequest = exported } label: {
                        SettingLabel("ファイルに保存・送る", symbol: "square.and.arrow.up", tint: .green)
                    }
                    .disabled(shareRequest != nil)
                    Text("曲 \(exported.summary.plays)件・記録 \(exported.summary.sessions)回・位置 \(exported.summary.locations)点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("書き出す")
            } footer: {
                Text("全部の記録（曲・歩いた道・位置）を1つのファイルにまとめます。「ファイル」アプリや iCloud Drive に保存しておくと、機種変更やアプリを入れ直したあとに戻せます。")
            }

            Section {
                Button {
                    showsImporter = true
                } label: {
                    SettingLabel("バックアップから戻す", symbol: "arrow.down.doc", tint: .orange)
                }
                .disabled(isWorking)
                if let resultText {
                    Text(resultText).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("読み戻す")
            } footer: {
                Text("ファイルの記録を足します。今ある記録は消したり書き換えたりしません。同じ曲の記録はすでにあれば飛ばします。")
            }
        }
        .overlay {
            if isWorking { ProgressView().controlSize(.large) }
        }
        .navigationTitle("バックアップ")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: shareRequest.map(ObjectIdentifier.init)) {
            if let shareRequest { await share(shareRequest) }
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            Task { await restore(url) }
        }
    }

    private func share(_ source: RecordBackup.Export) async {
        defer { if shareRequest === source { shareRequest = nil } }
        let worker = Task.detached(priority: .userInitiated) { try source.makeShareFile() }
        do {
            let file = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            let directory = file.deletingLastPathComponent()
            guard !Task.isCancelled, shareRequest === source else {
                try? FileManager.default.removeItem(at: directory)
                return
            }
            ActivityShare.present(temporaryFile: file, removing: directory)
        } catch {
            if !Task.isCancelled { TopBanner.shared.error("共有するバックアップを準備できませんでした") }
        }
    }

    private func export() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.coordinator.flushInputs()
            exported = try await RecordBackup.export(container: modelContext.container)
        } catch {
            TopBanner.shared.error("書き出せませんでした: \(error.localizedDescription)")
        }
    }

    private func restore(_ url: URL) async {
        guard !isWorking else { return }
        isWorking = true
        resultText = nil
        defer { isWorking = false }
        do {
            let summary = try await RecordBackup.restore(from: url, container: modelContext.container)
            resultText = "曲 \(summary.plays)件・記録 \(summary.sessions)回・位置 \(summary.locations)点を足しました"
                + (summary.skippedPlays > 0 ? "（すでにあった曲 \(summary.skippedPlays)件は飛ばしました）" : "")
            if summary.plays > 0 {
                let ids = summary.restoredPlayIDs
                let changes = RecordChanges.shared
                changes.playCountChanged()
                changes.playHistoryChanged(ids)
                changes.changed(widgetPlayIDs: ids, mapPlayIDs: ids)
                if let ids { SpotlightIndexer.recordsCompleted(ids) }
                else { SpotlightIndexer.reindex() }
            }
            if summary.containsLegacyArtwork { model.repairRestoredArtwork() }
            if summary.locations > 0 { model.coordinator.reloadTodayTrail() }
        } catch {
            TopBanner.shared.error("読み戻せませんでした: \(error.localizedDescription)")
        }
    }
}
