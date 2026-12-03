//
//  LookAheadRoutine.swift
//  ClickyCore
//
//  "Look ahead": a bot that takes initiative. Once each weekday morning it looks at what's coming in the next week in its
//  apps, files and memory, and when there's work worth proposing it says what it noticed and what it already drafted, and
//  offers the next steps on one [CHOOSE:] card. With nothing worth the owner's time it answers [SILENT] and nothing is
//  posted. It's an ordinary routine (Pause, Run now, catch-up and firing on one Mac all work as they do for any routine),
//  off until the owner switches it on for that bot, and it only ever reads and drafts: no sending, no coding runs, no
//  new routines. The app builds the prompt at each run (`BotsStore.lookAheadPrompt`), so a bot given new apps uses them.
//

import Foundation

public enum LookAheadRoutine {
    /// The routine's name, in the routine list and on its chat marker.
    public static let routineName = "Look ahead"
    /// The small label the routine list shows beside it.
    public static let label = "Look ahead"
    /// The routine's saved instruction, posted in the chat as the run's marker. The whole prompt is built at each run.
    public static let instruction = "Look at the week ahead and propose what's worth doing."
    /// Weekdays at 08:30, local time.
    public static let scheduleWords = "weekdays 08:30"
    public static let hour = 8
    public static let minute = 30
    /// How far ahead it looks.
    public static let daysAhead = 7
    /// At most this many next steps on the card, plus "Not now".
    public static let mostSteps = 3
    /// The words on the "do nothing" option.
    public static let notNow = "Not now"
    /// The switch's caption: each run is a model turn on the owner's subscription or key.
    public static let caption = "Runs once each weekday morning on this bot's model."

    /// What the bot is told on a look-ahead run. `job`: what the bot does (its description, else the start of its
    /// instructions). `apps`: the names of the apps it was given. `owner`: who it works for.
    public static func prompt(botName: String, job: String, apps: [String], owner: String) -> String {
        let job = job.trimmingCharacters(in: .whitespacesAndNewlines)
        let jobLine = job.isEmpty ? "You are \(botName)." : "You are \(botName). Your job: \(job)"
        let appsLine = apps.isEmpty
            ? "You have no apps right now, so look in your memory, your files and your chat."
            : "Look in your apps (\(apps.joined(separator: ", "))), your memory, your files and your chat."
        return [
            "Look ahead: this is your morning check, which \(owner) switched on for you.",
            jobLine,
            "\(appsLine) Find what is coming in the next \(daysAhead) days that touches your job: deadlines, renewals, meetings to prepare for, " +
                "replies still owed, numbers that are drifting, work that is due.",
            "If there is work worth proposing, you may prepare it first, but only as drafts and files: write a file in your memory folder and add a " +
                "line [FILE: file name] for each one. Then write a short morning message, two to five sentences: what you noticed, and what you " +
                "already prepared. Never say anything was sent, posted, booked or bought: nothing is until \(owner) says yes.",
            "End the message with exactly one card in this form: [CHOOSE: What should I do next? | First step: a few words | Second step: a few words | " +
                "\(notNow): leave it for today]. Offer at most \(mostSteps) concrete next steps, the one you'd pick first, and always \"\(notNow)\" last; " +
                "don't also list the steps in your words. Every step is more preparing or a review (draft, check, look into), never a send, " +
                "post, booking, purchase or deletion: if nobody answers, the chat takes the first step by itself after \(BotCallPrompt.autoPickMinutes) minutes.",
            "If nothing is worth \(owner)'s time this morning, answer with exactly \(RoutineQuiet.marker) and nothing else: nothing is posted.",
            "On this run, do not send, post, reply, book, buy, pay, move money or delete anything; do not start a coding run or write a ```prompt " +
                "block; do not set up a routine or write a ```routine block; and do not hand screen jobs to anyone. Those wait for \(owner)'s own words.",
        ].joined(separator: "\n")
    }
}
