import CoreLocation
import MapKit
import SwiftUI
import UIKit

/// 自宅を地図で指定する。自動で住所を推測せず、ユーザーが確かめた場所だけを端末内に保存する。
struct HomeRecordingSettings: View {
    private struct LocationRequest: Equatable {
        let id = UUID()
        let reusesRecent: Bool
    }

    @State private var home = HomePresence.shared
    @State private var position: MapCameraPosition = .automatic
    @State private var center: CLLocationCoordinate2D?
    @State private var locationRequest: LocationRequest?
    @State private var confirmsRemoval = false
    @State private var mapRowIsVisible = false
    @State private var showsMap = false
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
                mapRow
                Button("現在地を表示", systemImage: "location") {
                    locationRequest = LocationRequest(reusesRecent: false)
                }
                Button(home.coordinate == nil ? "地図の中心を自宅に設定" : "自宅を地図の中心に変更", systemImage: "house") {
                    guard let center else { return }
                    home.configure(center)
                    TopBanner.shared.done("自宅を設定しました")
                }.disabled(!showsMap || center == nil)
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
        // 画面の押し出しと、MapKit の初期化を重ねない。まだ地図の行まで見えていなければ待つ。
        .taskAfterNavigationAppearance(id: mapRowIsVisible) {
            guard mapRowIsVisible, !showsMap else { return }
            showsMap = true
            if home.coordinate != nil {
                home.refreshHomeState(reusingRecent: true)
            } else if locationRequest == nil {
                locationRequest = LocationRequest(reusesRecent: true)
            }
        }
        .task(id: locationRequest) {
            guard let request = locationRequest else { return }
            let fix = await home.mapFix(reusingRecent: request.reusesRecent)
            guard !Task.isCancelled, locationRequest == request else { return }
            locationRequest = nil
            if let fix { show(onMap: fix.coordinate) }
        }
        .confirmationDialog("自宅の設定を削除しますか？", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("削除", role: .destructive) { home.removeHome() }
        }
        .onAppear {
            if let coordinate = home.coordinate { show(onMap: coordinate) }
        }
    }

    private func show(onMap coordinate: CLLocationCoordinate2D) {
        center = coordinate
        position = .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 1000, longitudinalMeters: 1000))
    }

    @ViewBuilder
    private var mapRow: some View {
        if #available(iOS 18.0, *) {
            mapCard.onScrollVisibilityChange(threshold: 0.01) { mapRowIsVisible = $0 }
        } else {
            mapCard.onAppear { mapRowIsVisible = true }
        }
    }

    private var mapCard: some View {
        Group {
            if showsMap {
                Map(position: $position) {
                    UserAnnotation()
                    if let coordinate = home.coordinate {
                        Annotation("自宅", coordinate: coordinate) {
                            Image(systemName: "house.fill").padding(10).background(.regularMaterial, in: Circle())
                        }
                        MapCircle(center: coordinate, radius: 150).foregroundStyle(.blue.opacity(0.15))
                    }
                }
                .onMapCameraChange(frequency: .onEnd) { center = $0.region.center }
                .accessibilityIdentifier("settings.home.map")
            } else {
                Color(uiColor: .secondarySystemGroupedBackground)
            }
        }
        .overlay { Image(systemName: "plus").font(.title2.bold()).shadow(color: .white, radius: 2).allowsHitTesting(false) }
        .frame(height: 280)
    }
}
