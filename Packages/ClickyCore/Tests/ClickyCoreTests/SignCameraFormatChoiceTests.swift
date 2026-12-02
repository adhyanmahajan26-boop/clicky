import Foundation
import Testing
@testable import ClickyCore

/// The hand sign camera takes the format that shows the most of the sensor's height, so hands below the chest stay in.
struct SignCameraFormatChoiceTests {
    typealias Candidate = SignCameraFormatCandidate

    @Test func aFormatThatCropsTheHeightLoses() {
        // A 4:3 sensor (its biggest format 1280 × 960): 1280 × 720 cuts the top and bottom off; 640 × 480 shows it all.
        let candidates = [
            Candidate(width: 1280, height: 960, fastestFramesPerSecond: 30),
            Candidate(width: 1280, height: 720, fastestFramesPerSecond: 30),
            Candidate(width: 640, height: 480, fastestFramesPerSecond: 30),
        ]
        #expect(SignCameraFormatChoice.bestFormatIndex(among: candidates) == 2)
    }

    @Test func theSmallestFullViewPictureAtLeast640AcrossWins() {
        // A 16:9 sensor: 1920 × 1080 and 1280 × 720 show it all; 640 × 480 keeps the height but cuts the sides.
        let candidates = [
            Candidate(width: 1920, height: 1080, fastestFramesPerSecond: 30),
            Candidate(width: 640, height: 480, fastestFramesPerSecond: 30),
            Candidate(width: 1280, height: 720, fastestFramesPerSecond: 30),
            Candidate(width: 640, height: 360, fastestFramesPerSecond: 30),
        ]
        #expect(SignCameraFormatChoice.bestFormatIndex(among: candidates) == 3)
    }

    @Test func slowFormatsOnlyWhenNothingElseIsFastEnough() {
        // The 4:3 full sensor only at 10 a second: the fast 4:3 binned format wins over the 16:9 crop.
        let candidates = [
            Candidate(width: 4032, height: 3024, fastestFramesPerSecond: 10),
            Candidate(width: 1920, height: 1080, fastestFramesPerSecond: 30),
            Candidate(width: 1008, height: 756, fastestFramesPerSecond: 30),
        ]
        #expect(SignCameraFormatChoice.bestFormatIndex(among: candidates) == 2)
        let onlySlow = [Candidate(width: 1280, height: 960, fastestFramesPerSecond: 15)]
        #expect(SignCameraFormatChoice.bestFormatIndex(among: onlySlow) == 0)
        #expect(SignCameraFormatChoice.bestFormatIndex(among: []) == nil)
    }

    @Test func smallCamerasGiveTheirBiggestFullView() {
        let candidates = [
            Candidate(width: 320, height: 240, fastestFramesPerSecond: 30),
            Candidate(width: 480, height: 360, fastestFramesPerSecond: 30),
        ]
        #expect(SignCameraFormatChoice.bestFormatIndex(among: candidates) == 1)
    }
}
