import CoreLocation
import MapKit
import SwiftUI

/// 自宅を地図で指定する。自動で住所を推測せず、ユーザーが確かめた場所だけを端末内に保存する。
struct HomeRecordingSettings: View {
    @State private var home = HomePresence.shared
    @State private var position: MapCameraPosition = .automatic
    @State private var center: CLLocationCoordinate2D?
    @State private var followsNextFix = false
    @State private var confirmsRemoval = false
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                Toggle("自宅では記録を休む", isOn: Binding(get: { home.enabled }, set: { home.setEnabled($0) }))
                    .disabled(home.coordinate == nil)
                LabeledContent("現在の状態", value: home.status)
            } footer: {
                Text("自宅の近くでは位置と曲の記録を休み、外出すると再開します。音楽の再生は続けられます。設定前の記録は残ります。")
            }
            Section {
                Map(position: $position) {
                    UserAnnotation()
                    if let coordinate = home.coordinate {
                        Annotation("自宅", coordinate: coordinate) {
                            Image(systemName: "house.fill").padding(10).background(.regularMaterial, in: Circle())
                        }
                        MapCircle(center: coordinate, radius: 150).foregroundStyle(.blue.opacity(0.15))
                    }
                }
                .overlay { Image(systemName: "plus").font(.title2.bold()).shadow(color: .white, radius: 2).allowsHitTesting(false) }
                .frame(height: 280)
                .onMapCameraChange(frequency: .onEnd) { center = $0.region.center }
                Button("現在地を表示", systemImage: "location") {
                    followsNextFix = true
                    home.requestFix()
                }
                Button(home.coordinate == nil ? "地図の中心を自宅に設定" : "自宅を地図の中心に変更", systemImage: "house") {
                    guard let center else { return }
                    home.configure(center)
                    TopBanner.shared.done("自宅を設定しました")
                }.disabled(center == nil)
                if let error = home.error { Text(error).font(.footnote).foregroundStyle(.red) }
            } header: {
                Text("自宅の場所")
            } footer: {
                Text("地図を動かして、自宅を中央の＋に合わせてください。座標はこのiPhoneに保存します。自宅から約150m以内で到着、約250m以上離れると出発と判断します。GPSの精度によって切り替わりは遅れることがあります。")
            }
            Section {
                Toggle("外出・帰宅を通知", isOn: Binding(get: { home.notificationsEnabled }, set: { value in
                    Task { await home.setNotifications(value) }
                }))
            } footer: {
                Text("アプリを開いているときは「行ってらっしゃい！」「おかえりなさい！」を表示します。通知をオンにすると、アプリを閉じている間も知らせます。")
            }
            if !model.locationPermission.isAlways {
                Section {
                    Text("バックグラウンドでも出発と帰宅を見守るには、位置情報を「常に」許可してください。")
                    Link("iPhoneの設定を開く", destination: URL(string: UIApplication.openSettingsURLString)!)
                }
            }
            if home.coordinate != nil {
                Section {
                    Button("自宅の設定を削除", role: .destructive) { confirmsRemoval = true }
                }
            }
        }
        .navigationTitle("自宅で記録を休む")
        .settingsPage()
        .confirmationDialog("自宅の設定を削除しますか？", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("削除", role: .destructive) { home.removeHome() }
        }
        .onAppear {
            if let coordinate = home.coordinate {
                center = coordinate
                position = .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 1000, longitudinalMeters: 1000))
            } else {
                followsNextFix = true
            }
            home.requestFix()
        }
        .onChange(of: home.lastFix?.timestamp) {
            guard followsNextFix, let fix = home.lastFix else { return }
            followsNextFix = false
            center = fix.coordinate
            position = .region(MKCoordinateRegion(center: fix.coordinate, latitudinalMeters: 1000, longitudinalMeters: 1000))
        }
    }
}
