// Writes synthetic H.264 videos with AVFoundation, for runners without ffmpeg (the macOS image has none,
// and Homebrew can't install it there). Run on a Mac with Xcode:
//
//     xcrun swiftc -O -o writer scripts/ci/make_fixture_videos.swift && ./writer <out-dir> <count>
//
// Writes fixture-video-001.mp4 and on, 6 seconds at 30 frames a second: a grid of colored tiles with
// three boxes moving across it, so frames from the middle differ from the first and from other videos.
// Then three copies of the first video: compressed again in its own size, at half the size, and with its
// last 2 seconds cut off. They are written after it, so they are dated after it. Prints the number of
// videos written, copies included. Nothing about the runner or its owner goes into a file.
import AVFoundation
import CoreVideo
import Foundation

/// Repeatable numbers from a seed, so every run writes the same videos.
struct Lottery {
    var state: UInt64

    mutating func next(below limit: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(limit))
    }
}

typealias Color = (red: UInt8, green: UInt8, blue: UInt8)

struct Scene {
    let tiles: [Color]
    let boxes: [(color: Color, start: (Double, Double), speed: (Double, Double), size: Double)]

    init(seed: Int) {
        var pick = Lottery(state: UInt64(seed) &* 2_654_435_761 &+ 97)
        func shade() -> UInt8 { UInt8(40 + pick.next(below: 180)) }
        tiles = (0..<64).map { _ in (shade(), shade(), shade()) }
        boxes = (0..<3).map { _ in
            (
                color: (UInt8(pick.next(below: 256)), UInt8(pick.next(below: 256)), UInt8(pick.next(below: 256))),
                start: (Double(pick.next(below: 100)) / 100, Double(pick.next(below: 100)) / 100),
                speed: (Double(pick.next(below: 21) - 10) / 60, Double(pick.next(below: 21) - 10) / 60),
                size: 0.12 + Double(pick.next(below: 12)) / 100
            )
        }
    }

    /// The color at a place given in shares of the width and height, `seconds` into the video.
    func color(x: Double, y: Double, seconds: Double) -> Color {
        for box in boxes {
            let left = (box.start.0 + box.speed.0 * seconds).truncatingRemainder(dividingBy: 1)
            let top = (box.start.1 + box.speed.1 * seconds).truncatingRemainder(dividingBy: 1)
            let (bx, by) = (left < 0 ? left + 1 : left, top < 0 ? top + 1 : top)
            if x >= bx, x < bx + box.size, y >= by, y < by + box.size { return box.color }
        }
        return tiles[min(7, Int(y * 8)) * 8 + min(7, Int(x * 8))]
    }
}

enum Failure: Error {
    case cannotStart(String)
}

/// Writes one video of `width` x `height` pixels and `frames` frames. `bitRate` sets how hard it is compressed.
func write(_ scene: Scene, to url: URL, width: Int, height: Int, bitRate: Int, frames: Int = 180) throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitRate],
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    guard writer.startWriting() else { throw Failure.cannotStart(writer.error?.localizedDescription ?? "unknown") }
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<frames {
        while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
        guard let pool = adaptor.pixelBufferPool else { throw Failure.cannotStart("no pixel buffer pool") }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made else { throw Failure.cannotStart("no pixel buffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let seconds = Double(frame) / 30
        for y in 0..<height {
            for x in 0..<width {
                let rgb = scene.color(x: (Double(x) + 0.5) / Double(width), y: (Double(y) + 0.5) / Double(height), seconds: seconds)
                let pixel = base + y * rowBytes + 4 * x
                pixel[0] = rgb.blue
                pixel[1] = rgb.green
                pixel[2] = rgb.red
                pixel[3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed else { throw Failure.cannotStart(writer.error?.localizedDescription ?? "unfinished") }
}

let arguments = CommandLine.arguments
guard arguments.count == 3, let count = Int(arguments[2]), count >= 0 else {
    FileHandle.standardError.write(Data("usage: make_fixture_videos.swift <out-dir> <count>\n".utf8))
    exit(2)
}
let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
var written = 0
do {
    for n in stride(from: 1, through: count, by: 1) {
        let (width, height) = n % 2 == 1 ? (320, 240) : (240, 320)
        try write(Scene(seed: n), to: folder.appendingPathComponent(String(format: "fixture-video-%03d.mp4", n)),
                  width: width, height: height, bitRate: 800_000)
        written += 1
    }
    if count > 0 {
        try write(Scene(seed: 1), to: folder.appendingPathComponent("fixture-video-001~again.mp4"), width: 320, height: 240, bitRate: 150_000)
        try write(Scene(seed: 1), to: folder.appendingPathComponent("fixture-video-001~smaller.mp4"), width: 160, height: 120, bitRate: 200_000)
        try write(Scene(seed: 1), to: folder.appendingPathComponent("fixture-video-001~shorter.mp4"), width: 320, height: 240, bitRate: 800_000, frames: 120)
        written += 3
    }
} catch {
    FileHandle.standardError.write(Data("video \(written + 1) failed: \(error)\n".utf8))
}
print(written)
