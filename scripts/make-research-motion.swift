// 自作の検証用動画。実行: swift scripts/make-research-motion.swift
import AVFoundation
import CoreGraphics
import Foundation

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "SoundWalk/Debug/ResearchMotion.mp4")
try? FileManager.default.removeItem(at: output)
let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
let side = 320
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264,
    AVVideoWidthKey: side, AVVideoHeightKey: side,
    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 250_000]
])
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
    kCVPixelBufferWidthKey as String: side, kCVPixelBufferHeightKey as String: side,
    kCVPixelBufferCGImageCompatibilityKey as String: true,
    kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
])
writer.add(input)
guard writer.startWriting() else { fatalError("動画を作れませんでした") }
writer.startSession(atSourceTime: .zero)
for frame in 0..<96 {
    while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
    let pixels = buffer!
    CVPixelBufferLockBaseAddress(pixels, [])
    let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: side, height: side,
                            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    let phase = Double(frame) / 96 * 2 * Double.pi
    context.setFillColor(CGColor(red: 0.08, green: 0.06, blue: 0.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: side, height: side))
    for index in 0..<5 {
        let angle = phase + Double(index) * 2 * .pi / 5
        let x = 160 + cos(angle) * 90
        let y = 160 + sin(angle) * 90
        context.setFillColor(CGColor(red: CGFloat(index) / 8 + 0.3, green: 0.35,
                                    blue: 1 - CGFloat(index) / 8, alpha: 0.8))
        context.fillEllipse(in: CGRect(x: x - 65, y: y - 65, width: 130, height: 130))
    }
    CVPixelBufferUnlockBaseAddress(pixels, [])
    guard adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(frame), timescale: 24)) else {
        fatalError("フレームを書き出せませんでした")
    }
}
input.markAsFinished()
await writer.finishWriting()
guard writer.status == .completed else { fatalError("動画の書き出しに失敗しました") }
print("Created \(output.lastPathComponent)")
