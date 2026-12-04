//
//  MeetSettingsView.swift
//  leanring-buddy
//
//  Settings › Meetings: what Vello needs to join Google Meet on its own account (the setup checklist), the bot's
//  browser, the virtual mic, the names, the mode it joins in, and a box to send it into a meeting now.
//

import AppKit
import ClickyCore
import SwiftUI

struct MeetSettingsContent: View {
    @AppStorage(MeetSettings.browserKey) private var browserBundleID = ""
    @AppStorage(MeetSettings.voiceDeviceKey) private var voiceDeviceUID = ""
    @AppStorage(MeetSettings.selfNameKey) private var selfName = ""
    @AppStorage(MeetSettings.ownerNamesKey) private var ownerNames = ""
    @AppStorage(MeetSettings.modeKey) private var mode = MeetMode.participate.rawValue
    @AppStorage(MeetSettings.mutesMeetingKey) private var mutesMeeting = true
    @AppStorage(MeetSettings.alsoPlaysVelloKey) private var alsoPlaysVello = false
    @State private var checklist: [MeetChecklist.Item] = []
    @State private var outputs: [AudioDevices.Device] = []
    @State private var link = ""
    @State private var joinResult: String?

    private var installedBrowsers: [BotBrowserApp] {
        BotBrowserChoice.candidates.filter { MeetSettings.appURL(of: $0.bundleID) != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            TheoSection(title: "Send Vello into a meeting", hint: "Paste a Google Meet link, or tell Vello in a chat or on a call: \u{201C}join this meet: …\u{201D}. It joins with its camera off, turns captions on so it knows who said what, and writes the notes to ~/Vello Notes when the meeting ends.") {
                SettingRow(title: "Meeting link", detail: nil) {
                    HStack(spacing: 8) {
                        TextField("meet.google.com/abc-defg-hij", text: $link).textFieldStyle(.roundedBorder).frame(width: 240)
                        Button("Join") { join() }.buttonStyle(.theoPrimary).pointerCursor().disabled(MeetLink.url(from: link) == nil)
                    }
                }
                if let joinResult {
                    RowDivider()
                    Text(joinResult).font(TheoType.caption).foregroundColor(DS.Colors.textSecondary).padding(.horizontal, 14).padding(.vertical, 8)
                }
                RowDivider()
                SettingRow(title: "Joins to", detail: "Take part: talks when it fits and does what you ask. Only take notes: stays quiet unless called by name.") {
                    Picker("Mode", selection: $mode) {
                        ForEach(MeetMode.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                    .labelsHidden().frame(width: 170)
                }
            }

            TheoSection(title: "What Vello needs", hint: "Everything here is free. Vello's own Google account is one you make for it; Vello never uses yours.") {
                ForEach(Array(checklist.enumerated()), id: \.offset) { index, item in
                    if index > 0 { RowDivider() }
                    SettingRow(title: item.title, detail: item.detail) {
                        Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(item.isDone ? DS.Colors.success : DS.Colors.textTertiary)
                    }
                }
                RowDivider()
                SettingRow(title: "BlackHole", detail: "Or in Terminal: \(MeetSetupWords.blackHoleBrewCommand)") {
                    Button("Get BlackHole") { NSWorkspace.shared.open(MeetSetupWords.blackHoleURL) }.buttonStyle(.theoSecondary).pointerCursor()
                }
                RowDivider()
                SettingRow(title: "Hearing the meeting", detail: "macOS asks once to let Vello record the bot's browser's sound.") {
                    Button("Allow") {
                        AudioCapturePermission.request { _ in refresh() }
                    }
                    .buttonStyle(.theoSecondary).pointerCursor().disabled(TheoProfile.isTest || AudioCapturePermission.isGranted == true)
                }
            }

            TheoSection(title: "Vello's browser and voice", hint: "Sign in to Vello's Google account in this browser once, and in Meet's settings there pick BlackHole as the microphone. Your everyday Chrome is never used.") {
                SettingRow(title: "Browser", detail: nil) {
                    Picker("Browser", selection: $browserBundleID) {
                        Text("Pick one").tag("")
                        ForEach(installedBrowsers, id: \.bundleID) { Text($0.name).tag($0.bundleID) }
                    }
                    .labelsHidden().frame(width: 200)
                }
                RowDivider()
                SettingRow(title: "Virtual mic", detail: "Vello's voice goes into the meeting through this.") {
                    Picker("Virtual mic", selection: $voiceDeviceUID) {
                        Text("BlackHole (automatic)").tag("")
                        ForEach(outputs, id: \.uid) { Text($0.name).tag($0.uid) }
                    }
                    .labelsHidden().frame(width: 200)
                }
                RowDivider()
                SettingRow(title: "Keep the meeting off this Mac's speakers", detail: "You're in the meeting on your own device, so you'd hear it twice.") {
                    Toggle("Keep the meeting off this Mac's speakers", isOn: $mutesMeeting).toggleStyle(.switch).labelsHidden()
                }
                RowDivider()
                SettingRow(title: "Also play Vello here", detail: "Hear Vello's voice on this Mac as well.") {
                    Toggle("Also play Vello here", isOn: $alsoPlaysVello).toggleStyle(.switch).labelsHidden()
                }
            }

            TheoSection(title: "Names in Meet", hint: "Only your words give Vello work in a meeting: using your Mac, telling bots, sharing your screen. Anyone can ask it questions.") {
                SettingRow(title: "Vello's name there", detail: "As Vello's Google account shows in Meet.") {
                    TextField("Vello", text: $selfName).textFieldStyle(.roundedBorder).frame(width: 200)
                }
                RowDivider()
                SettingRow(title: "Your name there", detail: "As your account shows in Meet. Several, separated by commas.") {
                    TextField(ClickySettings.ownerName.isEmpty ? "Your name" : ClickySettings.ownerName, text: $ownerNames).textFieldStyle(.roundedBorder).frame(width: 200)
                }
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: browserBundleID) { _ in refresh() }
        .onChange(of: selfName) { _ in refresh() }
    }

    private func refresh() {
        checklist = MeetSettings.checklist()
        outputs = AudioDevices.outputs()
    }

    private func join() {
        guard let url = MeetLink.url(from: link) else { return }
        joinResult = TheoCallController.joinMeet(link: url, mode: MeetMode(rawValue: mode)) ?? "Vello is on its way into the meeting."
    }
}
