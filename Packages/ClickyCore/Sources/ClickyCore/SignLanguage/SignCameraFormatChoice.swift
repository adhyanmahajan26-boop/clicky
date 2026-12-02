//
//  SignCameraFormatChoice.swift
//  ClickyCore
//
//  Which of a camera's formats the hand sign camera uses. Signing happens below the face, down to the waist, and a
//  laptop's head-and-chest picture cut the hands out of most frames (the ISL reader went from 77.7% to 4-8% right,
//  2 Dec 2026). So the tallest view wins: the format that shows the most of the sensor's height, then its width, at a
//  frame rate that keeps up with signing, at the fewest pixels that still give Vision 640 across (more pixels only
//  slow Vision down).
//
//  macOS doesn't give a format's field of view (AVCaptureDevice.Format.videoFieldOfView is iOS only), so the view is
//  judged by shape: the format with the most pixels is taken as the whole sensor, and a format of another shape is a
//  centre crop of it. One wider than the sensor's shape (16:9 on a 4:3 sensor) loses top and bottom; one narrower
//  (4:3 on a 16:9 sensor) loses only the sides.
//

import Foundation

/// One format a camera offers, as AVFoundation describes it.
public struct SignCameraFormatCandidate: Equatable, Sendable {
    public var width: Int
    public var height: Int
    /// The fastest frame rate the format allows.
    public var fastestFramesPerSecond: Double

    public init(width: Int, height: Int, fastestFramesPerSecond: Double) {
        self.width = width
        self.height = height
        self.fastestFramesPerSecond = fastestFramesPerSecond
    }

    var widthOverHeight: Double { height > 0 ? Double(width) / Double(height) : 0 }
    var pixelCount: Int { width * height }

    /// The share of the sensor's height this format shows, for a sensor of shape `sensorWidthOverHeight`.
    func shareOfSensorHeight(sensorWidthOverHeight: Double) -> Double {
        guard widthOverHeight > 0 else { return 0 }
        return widthOverHeight <= sensorWidthOverHeight ? 1 : sensorWidthOverHeight / widthOverHeight
    }

    /// The share of the sensor's width this format shows.
    func shareOfSensorWidth(sensorWidthOverHeight: Double) -> Double {
        guard sensorWidthOverHeight > 0 else { return 0 }
        return widthOverHeight >= sensorWidthOverHeight ? 1 : widthOverHeight / sensorWidthOverHeight
    }
}

public enum SignCameraFormatChoice {
    /// The least frame rate that keeps up with signing (the reader brings any rate to 30 a second; 15 cost about 3
    /// points, uneven drops far more).
    public static let leastFramesPerSecond: Double = 24
    /// Shares within this much count as the same.
    static let sameShareTolerance = 0.01
    /// The fewest pixels across Vision should get.
    public static let leastWidth = 640

    /// The index of the format to use, or nil for an empty list (keep the camera's own choice). Tallest view first,
    /// then widest, then the smallest picture at least 640 across (or the largest, when none is that wide).
    public static func bestFormatIndex(among candidates: [SignCameraFormatCandidate]) -> Int? {
        guard let sensor = candidates.max(by: { $0.pixelCount < $1.pixelCount }) else { return nil }
        let sensorShape = sensor.widthOverHeight
        let fastEnough = candidates.indices.filter { candidates[$0].fastestFramesPerSecond >= leastFramesPerSecond }
        var remaining = fastEnough.isEmpty ? Array(candidates.indices) : fastEnough

        let tallest = remaining.map { candidates[$0].shareOfSensorHeight(sensorWidthOverHeight: sensorShape) }.max() ?? 0
        remaining = remaining.filter { candidates[$0].shareOfSensorHeight(sensorWidthOverHeight: sensorShape) >= tallest - sameShareTolerance }
        let widest = remaining.map { candidates[$0].shareOfSensorWidth(sensorWidthOverHeight: sensorShape) }.max() ?? 0
        remaining = remaining.filter { candidates[$0].shareOfSensorWidth(sensorWidthOverHeight: sensorShape) >= widest - sameShareTolerance }

        let wideEnough = remaining.filter { candidates[$0].width >= leastWidth }
        if !wideEnough.isEmpty {
            return wideEnough.min { candidates[$0].pixelCount < candidates[$1].pixelCount }
        }
        return remaining.max { candidates[$0].pixelCount < candidates[$1].pixelCount }
    }
}
