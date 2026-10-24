import Foundation
import MetricKit

/// 開発用: iOS が1日ごとにまとめて渡してくれる電池の使い方（MetricKit）を、移動ログに残す。
/// 裏で動いていた時間・位置情報をどの精度で使った時間・CPU の時間・通信の量が分かる（前の日の分が、翌日に起動したときに届く）
final class EnergyMetrics: NSObject, MXMetricManagerSubscriber {
    static let shared = EnergyMetrics()

    func start() {
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        let lines = payloads.map(Self.summary)
        Task { @MainActor in
            for line in lines { AppEventLog.record("metrics", line) }
        }
    }

    private static func summary(_ payload: MXMetricPayload) -> String {
        func seconds(_ value: Measurement<UnitDuration>?) -> Int {
            Int(value?.converted(to: .seconds).value ?? 0)
        }
        func megabytes(_ value: Measurement<UnitInformationStorage>?) -> Int {
            Int(value?.converted(to: .megabytes).value ?? 0)
        }
        let time = payload.applicationTimeMetrics
        let location = payload.locationActivityMetrics
        let network = payload.networkTransferMetrics
        var parts = [
            "from=\(payload.timeStampBegin.formatted(.iso8601))",
            "to=\(payload.timeStampEnd.formatted(.iso8601))",
            "fg=\(seconds(time?.cumulativeForegroundTime))",
            "bg=\(seconds(time?.cumulativeBackgroundTime))",
            "bgAudio=\(seconds(time?.cumulativeBackgroundAudioTime))",
            "bgLocation=\(seconds(time?.cumulativeBackgroundLocationTime))",
            "cpu=\(seconds(payload.cpuMetrics?.cumulativeCPUTime))",
            "gpsBest=\(seconds(location?.cumulativeBestAccuracyTime))",
            "gpsNav=\(seconds(location?.cumulativeBestAccuracyForNavigationTime))",
            "loc10m=\(seconds(location?.cumulativeNearestTenMetersAccuracyTime))",
            "loc100m=\(seconds(location?.cumulativeHundredMetersAccuracyTime))",
            "loc1km=\(seconds(location?.cumulativeKilometerAccuracyTime))",
            "cellMB=\((megabytes(network?.cumulativeCellularUpload)) + megabytes(network?.cumulativeCellularDownload))",
            "wifiMB=\((megabytes(network?.cumulativeWifiUpload)) + megabytes(network?.cumulativeWifiDownload))",
        ]
        if let disk = payload.diskIOMetrics {
            parts.append("diskWriteMB=\(megabytes(disk.cumulativeLogicalWrites))")
        }
        return parts.joined(separator: " ")
    }
}
