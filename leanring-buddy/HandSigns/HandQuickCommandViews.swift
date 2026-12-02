//
//  HandQuickCommandViews.swift
//  leanring-buddy
//
//  Hand quick commands on screen: a one-line strip on the hand sign panel (the command a held gesture is on its way to,
//  a countdown or question waiting, and a button for the cheat sheet), the cheat sheet itself (every gesture and what
//  it does, in plain words), and the Settings › Accessibility rows to turn each command off or give it another gesture.
//

import ClickyCore
import SwiftUI

// MARK: - The panel's strip

struct HandQuickCommandsStrip: View {
    @ObservedObject var runner: HandQuickCommandRunner
    let mode: HandSignMode
    @State private var showsCheatSheet = false

    /// What the strip adds to the panel's height while quick commands are on.
    static let height: CGFloat = 30

    private static let ringColor = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        if runner.isActive(in: mode) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised").font(.system(size: 11, weight: .semibold)).foregroundColor(.white.opacity(0.6))
                    .accessibilityHidden(true)
                Text(statusWords)
                    .font(TheoType.caption)
                    .foregroundColor(runner.pendingStep != nil ? Self.ringColor : .white.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if runner.heldCommand != nil && runner.pendingStep == nil {
                    ProgressView(value: runner.heldFraction)
                        .progressViewStyle(.linear)
                        .tint(Self.ringColor)
                        .frame(width: 44)
                }
                Spacer(minLength: 4)
                Button {
                    showsCheatSheet.toggle()
                } label: {
                    Text("Gestures").font(TheoType.label).foregroundColor(.white.opacity(0.8))
                        .padding(.horizontal, 8).frame(height: 20)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Show every quick command gesture")
                .popover(isPresented: $showsCheatSheet, arrowEdge: .leading) {
                    HandQuickCommandsCheatSheet(book: runner.book)
                }
            }
            .frame(height: Self.height - 8)
        }
    }

    private var statusWords: String {
        if let pendingStep = runner.pendingStep {
            switch pendingStep.kind {
            case .countdown: return "\(pendingStep.command.displayName) soon. Fist cancels."
            case .waitingForYes: return "\(pendingStep.command.displayName)? Thumb up for yes."
            }
        }
        if let heldCommand = runner.heldCommand { return "Hold for \(heldCommand.displayName)…" }
        return "Quick commands: hold a gesture still"
    }
}

// MARK: - The cheat sheet

struct HandQuickCommandsCheatSheet: View {
    let book: HandQuickCommandBook

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quick commands").font(TheoType.headline).foregroundColor(DS.Colors.textPrimary)
            Text("One hand in view, the other down. Rest a moment, then hold the gesture still for about a second.")
                .font(TheoType.caption).foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(HandQuickCommand.allCases, id: \.self) { command in
                    if let gesture = book.gesture(for: command) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(command.displayName)
                                .font(TheoType.bodyMedium).foregroundColor(DS.Colors.textPrimary)
                                .frame(width: 104, alignment: .leading)
                            Text(gesture.plainWords)
                                .font(TheoType.caption).foregroundColor(DS.Colors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            Text("Click, close and undo count down first; a click on Send, Delete, Buy and the like waits for your thumb up. Change gestures in Settings › Accessibility.")
                .font(TheoType.micro).foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 340)
    }
}

// MARK: - Settings

struct HandQuickCommandsSettingsRows: View {
    @ObservedObject var runner: HandQuickCommandRunner

    private static let offTag = "off"

    var body: some View {
        SettingRow(title: "Quick commands",
                   detail: "Easy one-hand gestures for clicking, scrolling, back, undo, yes and stop, in Sign to text and Hand shortcuts. Hold one still for about a second.") {
            Toggle("Quick commands", isOn: $runner.isOn).toggleStyle(.switch).labelsHidden()
                .pointerCursor()
        }
        if runner.isOn {
            ForEach(HandQuickCommand.allCases, id: \.self) { command in
                RowDivider()
                commandRow(command)
            }
            RowDivider()
            SettingRow(title: "Quick commands: start again", detail: "Every command back on, with its first gesture.") {
                Button("Restore") { runner.restoreDefaults() }
                    .buttonStyle(.bordered)
                    .pointerCursor()
                    .help("Put every quick command back on its first gesture")
            }
        }
    }

    private func commandRow(_ command: HandQuickCommand) -> some View {
        SettingRow(title: command.displayName, detail: command.detail) {
            Picker(command.displayName, selection: Binding(
                get: { runner.book.gesture(for: command)?.rawValue ?? Self.offTag },
                set: { value in
                    if let gesture = HandQuickGesture(rawValue: value) {
                        runner.setGesture(gesture, for: command)
                    } else {
                        runner.turnOff(command)
                    }
                }
            )) {
                Text("Off").tag(Self.offTag)
                ForEach(HandQuickGesture.allCases, id: \.self) { gesture in
                    Text(gestureName(gesture, for: command)).tag(gesture.rawValue)
                }
            }
            .labelsHidden().frame(width: 230)
            .pointerCursor()
            .help("Pick a gesture: one another command uses swaps with it")
        }
    }

    /// The gesture's short name, what has it now (a pick swaps), and whether it takes fine finger control.
    private func gestureName(_ gesture: HandQuickGesture, for command: HandQuickCommand) -> String {
        var name = gesture.shortName
        if gesture.needsFineFingerControl { name += " (fingers)" }
        if let owner = runner.book.command(for: gesture), owner != command { name += " · now \(owner.displayName)" }
        return name
    }
}
