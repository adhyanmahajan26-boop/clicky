import Foundation
import Testing
@testable import ClickyCore

/// The camera advice says what a person can change, only once a problem has lasted, and never flickers.
struct SignCameraFramingTests {
    /// A frame with the shoulders `shoulderWidth` apart around `centreX`, and a hand (with its wrist) when `handSeen`.
    static func frame(shoulderWidth: Float = 0.25, shoulderY: Float = 0.45, centreX: Float = 0.5, handSeen: Bool = true, wristWithoutHand: Bool = false,
                      personSeen: Bool = true) -> SignLandmarkFrame {
        var frame = SignLandmarkFrame()
        guard personSeen else { return frame }
        frame[SignBodyPoint.nose.pointIndex] = SignLandmarkPoint(x: centreX, y: 0.25, confidence: 0.9)
        frame[SignBodyPoint.leftShoulder.pointIndex] = SignLandmarkPoint(x: centreX + shoulderWidth / 2, y: shoulderY, confidence: 0.9)
        frame[SignBodyPoint.rightShoulder.pointIndex] = SignLandmarkPoint(x: centreX - shoulderWidth / 2, y: shoulderY, confidence: 0.9)
        if handSeen || wristWithoutHand {
            frame[SignBodyPoint.rightWrist.pointIndex] = SignLandmarkPoint(x: centreX - 0.05, y: 0.55, confidence: 0.9)
        }
        if handSeen {
            for pointIndex in SignLandmarkLayout.rightHandPointRange {
                frame[pointIndex] = SignLandmarkPoint(x: centreX - 0.05, y: 0.5, confidence: 0.9)
            }
        }
        return frame
    }

    /// Feeds `seconds` of frames at 30 a second from `startTime`, made by `makeFrame(frameNumber)`; returns the last answer.
    @discardableResult
    static func feed(_ advisor: inout SignCameraFramingAdvisor, from startTime: Double = 0, seconds: Double, framesPerSecond: Double = 30,
                     brightness: Double? = nil, makeFrame: (Int) -> SignLandmarkFrame) -> SignCameraAdvice? {
        var answer: SignCameraAdvice?
        let frameCount = Int(seconds * framesPerSecond)
        for frameNumber in 0..<frameCount {
            answer = advisor.observe(makeFrame(frameNumber), at: startTime + Double(frameNumber) / framesPerSecond, pictureBrightness: brightness)
        }
        return answer
    }

    @Test func aGoodPictureGetsNoAdvice() {
        var advisor = SignCameraFramingAdvisor()
        #expect(Self.feed(&advisor, seconds: 4) { _ in Self.frame() } == nil)
    }

    @Test func aLaptopHeadAndChestPictureIsTooClose() {
        // The measured laptop crop: shoulders across 0.59 of a 640 x 480 picture, their line at 70% of the height, so
        // 0.38 shoulder widths of room below them.
        var advisor = SignCameraFramingAdvisor(pictureWidth: 640, pictureHeight: 480)
        #expect(Self.feed(&advisor, seconds: 2) { _ in Self.frame(shoulderWidth: 0.59, shoulderY: 0.7) } == .tooClose)
        // A phone's tall picture with the same shoulder share has room for the hands: not too close.
        var tallAdvisor = SignCameraFramingAdvisor(pictureWidth: 1080, pictureHeight: 1920)
        #expect(Self.feed(&tallAdvisor, seconds: 2) { _ in Self.frame(shoulderWidth: 0.59, shoulderY: 0.5) } == nil)
        #expect(SignCameraAdvice.tooClose.line.contains("Move back"))
    }

    @Test func handsInUnderSeventyPercentOfSigningFramesLeaveThePicture() {
        var advisor = SignCameraFramingAdvisor()
        // Hands in 2 of every 4 frames while signing: below the 70% bar.
        #expect(Self.feed(&advisor, seconds: 3) { Self.frame(handSeen: $0 % 4 < 2) } == .handsLeaveThePicture)
        // Hands in 9 of every 10 frames: fine.
        var steadyAdvisor = SignCameraFramingAdvisor()
        #expect(Self.feed(&steadyAdvisor, seconds: 3) { Self.frame(handSeen: $0 % 10 != 0) } == nil)
    }

    @Test func restingHandsOutOfThePictureAreNotAProblem() {
        // Signing, then hands down out of the picture for good: the signing span itself had hands all along.
        var advisor = SignCameraFramingAdvisor()
        Self.feed(&advisor, seconds: 1.5) { _ in Self.frame() }
        #expect(Self.feed(&advisor, from: 1.5, seconds: 4) { _ in Self.frame(handSeen: false) } == nil)
    }

    @Test func armsWithoutHandsAskForLight() {
        var advisor = SignCameraFramingAdvisor()
        #expect(Self.feed(&advisor, seconds: 2) { _ in Self.frame(handSeen: false, wristWithoutHand: true) } == .handsNotSeen)
    }

    @Test func darknessComesFirst() {
        var advisor = SignCameraFramingAdvisor()
        #expect(Self.feed(&advisor, seconds: 2, brightness: 0.05) { _ in Self.frame(shoulderWidth: 0.6, shoulderY: 0.7) } == .tooDark)
    }

    @Test func nobodyAndOffToTheSideAndSlowCamera() {
        var empty = SignCameraFramingAdvisor()
        #expect(Self.feed(&empty, seconds: 2) { _ in Self.frame(personSeen: false) } == .nobodyInPicture)
        var aside = SignCameraFramingAdvisor()
        #expect(Self.feed(&aside, seconds: 2) { _ in Self.frame(centreX: 0.85) } == .offToTheSide)
        var slow = SignCameraFramingAdvisor()
        #expect(Self.feed(&slow, seconds: 5, framesPerSecond: 8) { _ in Self.frame() } == .slowCamera)
    }

    @Test func adviceWaitsAMomentAndStaysAMoment() {
        var advisor = SignCameraFramingAdvisor()
        // Under the 1 s wait nothing shows.
        #expect(Self.feed(&advisor, seconds: 0.8) { _ in Self.frame(shoulderWidth: 0.6, shoulderY: 0.7) } == nil)
        #expect(Self.feed(&advisor, from: 0.8, seconds: 0.5) { _ in Self.frame(shoulderWidth: 0.6, shoulderY: 0.7) } == .tooClose)
        // The person moves back: the line stays up a moment (the window still holds close frames, and the line is
        // kept at least 2.5 s), then goes.
        #expect(Self.feed(&advisor, from: 1.3, seconds: 0.5) { _ in Self.frame() } == .tooClose)
        #expect(Self.feed(&advisor, from: 1.8, seconds: 6) { _ in Self.frame() } == nil)
    }
}
