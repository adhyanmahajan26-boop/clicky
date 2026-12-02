// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ClickyCore",
    platforms: [.macOS("14.2")],
    products: [
        .library(name: "ClickyCore", targets: ["ClickyCore"]),
        .executable(name: "cwb-check", targets: ["cwb-check"]),
        .executable(name: "code-agent-args", targets: ["code-agent-args"]),
        .executable(name: "fingerspell-eval", targets: ["fingerspell-eval"]),
        .executable(name: "sign-extract", targets: ["sign-extract"]),
        .executable(name: "sign-eval", targets: ["sign-eval"]),
        .executable(name: "quick-command-eval", targets: ["quick-command-eval"]),
        .executable(name: "question-answer-eval", targets: ["question-answer-eval"]),
        .executable(name: "signed-line-brain-check", targets: ["signed-line-brain-check"])
    ],
    dependencies: [
        // Whiteboard math rendering (MTMathImage). Pinned; see docs/v2/PENDING_LIVE_TESTS.md (P4).
        .package(url: "https://github.com/mgriebling/SwiftMath", exact: "1.7.3")
    ],
    targets: [
        .target(name: "ClickyCore", dependencies: [.product(name: "SwiftMath", package: "SwiftMath")]),
        // Whiteboard parse check for evals: `swift run cwb-check <file>`.
        .executableTarget(name: "cwb-check", dependencies: ["ClickyCore"]),
        // The Code-mode agent's exact argv/settings as JSON, for Tools/codeprobe.sh.
        .executableTarget(name: "code-agent-args", dependencies: ["ClickyCore"]),
        // How well Spell to text reads photos of real hands, through Apple Vision: `swift run fingerspell-eval asl <folder>`.
        .executableTarget(name: "fingerspell-eval", dependencies: ["ClickyCore"]),
        // Sign to text training data: videos and photos to Apple Vision landmarks (Tools/signs/SPEC.md):
        // `swift run -c release sign-extract videos --list clips.tsv --out <folder>`.
        .executableTarget(name: "sign-extract", dependencies: ["ClickyCore"]),
        // Sign to text accuracy the way the app reads: landmark clips (or a video) through the live reader and the
        // Core ML models: `swift run -c release sign-eval clips --manifest m.csv --clips <folder> --models <folder> --language asl`.
        .executableTarget(name: "sign-eval", dependencies: ["ClickyCore"]),
        // How often the hand quick commands fire by mistake while people sign: landmark clips through the app's detector:
        // `swift run -c release quick-command-eval --name popsign --manifest m.csv --clips <folder> --sample 300`.
        .executableTarget(name: "quick-command-eval", dependencies: ["ClickyCore"]),
        // How often a waiting sign question would be answered by mistake (nod, shake, fingers, thumbs) while people sign:
        // `swift run -c release question-answer-eval --name popsign --manifest m.csv --clips <folder> --sample 2000`.
        .executableTarget(name: "question-answer-eval", dependencies: ["ClickyCore"]),
        // Signed lines through a real brain outside the app (prompts out, replies in, steps classified, never run):
        // `swift run signed-line-brain-check prompts <folder>`, then `… check <folder>`.
        .executableTarget(name: "signed-line-brain-check", dependencies: ["ClickyCore"]),
        .testTarget(name: "ClickyCoreTests", dependencies: ["ClickyCore"], exclude: ["Fixtures", "Goldens"])
    ],
    swiftLanguageModes: [.v5]
)
