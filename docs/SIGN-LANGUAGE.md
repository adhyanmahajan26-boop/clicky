# Sign language: Spell to text and Sign to text

Hand signs live in Settings › **Accessibility** (for people who sign, or who can't use their voice or hands the
usual way), turned on by its Accessibility mode switch. Mac only.

Settings › Accessibility › What signs do › **Spell to text**. The camera reads finger-spelled
letters and signs the owner taught, the panel builds the words, and Send hands them to Vello's chat (which can
pass them to Pointer Assistant or a Cursor run), straight to Pointer Assistant, or types them into the app in front.

Code: ClickyCore `HandSigns/Fingerspelling.swift` (pure, tested in `FingerspellingTests`), the app's
`HandSigns/HandSignController.swift` (camera, sending, teaching), `HandSignPanel.swift`, `HandSignSettings.swift`.

## How a frame is read

1. Apple Vision's hand pose finds up to two hands, 21 joints each, about 12 frames a second, on the Mac.
2. `HandShapeMeasure` turns one hand into 16 numbers measured in palm lengths: how far each finger reaches past
   its knuckle, where the thumb tip sits, thumb-to-fingertip distances, index-to-middle spread and crossing, the
   hand's tilt, and each finger's straightness. Left and right hands, near and far, measure the same. Up to 5
   joints Vision couldn't see are filled in from their neighbours. Two hands make 35 numbers.
3. `ASLFingerspelling` picks the nearest of 24 letter shapes (each the middle of about 55 photos of that letter
   as Vision sees them, from `fingerspell-eval shapes`), or nothing when no shape is within 2.5.
4. `TaughtSignBook` holds the owner's own signs (6 looks each when taught, up to 30 kept), read by the nearest
   look with the same number of hands; two-hand signs are also tried mirrored. A taught sign wins when nearer.
5. `FingerspellingSession`: a letter held 0.5 s counts once (a small bounce lets the same letter count again),
   no hand for 1 s ends the word, thumbs down held 0.8 s deletes, the spread open hand ("5") held 1 s sends.

## Measured accuracy (Apple Vision, `fingerspell-eval`, November 2026)

Photos from two public GitHub collections, read only for measuring and never committed: the Kaggle "ASL
Alphabet" set (60 photos a letter, one signer), a second ASL signer's webcam photos (2 a letter), and an ISL
alphabet set (702 photos, 23 letters, small 128-pixel pictures with pasted backgrounds).

| Test | Photos with a hand | Read as a letter | Right when read | Right overall |
| --- | --- | --- | --- | --- |
| ASL built in, a signer the shapes were not made from | 47 | 83% | 87% | 72% |
| ASL built in, the signer the shapes were made from (optimistic) | 1,349 | 84% | 93% | 78% |
| ASL, 5 photos of each letter taught, same signer | 1,198 | 90% | 93% | 84% |
| ISL, 5 photos of each letter taught | 387 | 65% | 81% | 52% |
| ISL, 10 photos of each letter taught | 253 | 75% | 85% | 64% |

Vision found a hand in 94% to 98% of the ASL photos and 76% of the small ISL ones. The ASL cross-signer test is
only 47 photos, so treat 72% as "around 7 in 10", not a precise number. Live use differs from photos: the hold
and bounce rules hide single bad frames, but light, framing and speed matter more.

## What it can't read

- **M and N** almost never (1 of 28 and 6 of 37 photos): the thumb hides under the fingers and Vision drops
  those joints. **T** is often read as **A**, and **U/V/R**, **K/V** and **E/S** get mixed up now and then.
- **J and Z** (they move), and every other moving sign: most ASL and ISL words are movements, not shapes.
- **Signed sentences**, facial grammar and body movement: only hands are read, one still shape at a time.
- **ISL out of the box (Experimental)**: the app ships the letter model `SignSpellISL` (25-26 two-handed letters,
  not J and Z, which move), so Spell to text reads ISL letters by itself. Measured on photos of a signer it never saw
  (ISLAN signer 6, 25 photos): 15 of 25 letters right (60%); on photos of the same people it was trained on (the
  multimodal set names no signers): 82% (56 of 68). Calibrated to answer only when sure, it answered 72% of the
  test photos and was right on 85% of those. The training photos are close-ups of hands at chest height, not a
  laptop camera's view, so expect less on your own camera until there is data from one. Without the model, ISL reads
  taught signs only: teaching works, at about 5 to 6 in 10 letters right from a few photos each.

## Sign to text (Experimental)

Settings › Accessibility › What signs do › **Sign to text**. The camera reads about 30 frames a second; Apple Vision
gives each frame's hands and body (61 landmarks, Tools/signs/SPEC.md); a stretch of signing between rests is read by
small Core ML models and becomes a line of words, sent to Vello's chat, Pointer Assistant or the app in front.

**ISL reading works best for the signers it learned from.** Every number below that is high was measured on the same
people the models were trained on. For new people signing the same signs (INCLUDE signers it never saw) it gets about
7 in 10 words right; signs from other regions often differ, and on another dataset's signers (ISL-CSLTR) it reads
almost none. Expect "?" often. Settings says: "Reads 261 ISL signs and short runs of them. For new people signing the
same signs it gets about 7 in 10 right; signs from other regions often differ. Expect it to show ? often."

What ships, in the app's `Contents/Resources/SignModels` (Resources/SignModels in the repo; a model in the data folder
`~/Library/Application Support/Theo/SignModels` is taken first), float16, 23 MB in all:

- `SignWordsISL`: 261 ISL words from INCLUDE, with a "not sure" threshold of 0.95.
- `SignSentencesISL`: the same words in short runs without rests between them.
- `SignSpellISL`: ISL letters (not J and Z), also used by Spell to text.
- `SignWordsASL`: 562 ASL signs from PopSign, with a "not sure" threshold of 0.95.
- `SignSpellASL`: ASL finger-spelling on the move (phrases, letters and digits), from FSboard.
- No ASL sentence model yet, so every ASL stretch is read as one sign or one spelled word. With no saved choice the
  language follows the Mac: ISL on a Mac set to an Indian region or Hindi, ASL elsewhere (a saved choice always wins); a language without models says "<language> isn't
  in this build yet. It arrives in an update."

### Today's numbers (November 2026), each with what it was measured on

| What | Measured on | Result |
| --- | --- | --- |
| Word model, whole clip | INCLUDE's official test list (813 clips). INCLUDE names no signers, and its lists share them: the test clips are other takes by people in training | 96.9% right first guess, 99.5% in the top 5 |
| Word model, signers it never saw | INCLUDE leave-one-signer-out: 4 signers held out in turn (2 men, 2 women, 1,115 clips), each model trained without them (120 epochs, one seed until a 3-seed run replaces it). INCLUDE names no signers: we identified them ourselves from its recording sessions (Tools/signs/studio/include_signers) | 69.6% right first guess, 89.3% in the top 5 (63.8% to 76.5% by signer) |
| The same, trained with the hand turn and camera height changes | The same 4 held-out signers, 1,115 clips, one seed | 72.6% right first guess, 90.9% in the top 5 (66.1% to 78.4% by signer); not yet the model that ships |
| Through the app's own pipeline, threshold off | The same test list, 815 clips, read as the camera would (`sign-eval clips`) | 95.3% right |
| With the 0.95 threshold | The same 815 clips | 78.9% answered, 98.4% right when it answers, 21.1% shown as "?" |
| With the 0.95 threshold, words it was never taught | 3 folds, each holding out a tenth of the words (2,190 taught and 251 never-taught test clips) | Taught signs: 80% answered, 99% right when answered; never-taught signs wrongly given a word 8.8% of the time |
| Runs of signs | 200 streams built by joining 2 to 5 INCLUDE test clips with no rest between them (`sign-eval stream`); built, not real fluent signing | 7.5% word error rate; 97.4% of the words read were right |
| Real fluent sentences by other signers | ISL-CSLTR sentence videos, 287 of their sign glosses being INCLUDE words | 1 of 287 found |
| ISL letters | ISLAN signer 6, a signer it never saw (25 photos) | 15 of 25 right (60%) |
| ISL letters | Photos of the people it was trained on (multimodal set) | 82% (56 of 68) |

Float16 and float32 read exactly alike on the INCLUDE test clips and the built streams, and on the unseen signer's
letters; on 455 multimodal photos 454 got the same top letter.

### ASL (Experimental), measured on signers it never saw

PopSign and FSboard split their recordings by person, so every ASL number here is on people the models never saw.

| What | Measured on | Result |
| --- | --- | --- |
| Word model, whole clip (Python) | PopSign's 10 test signers, 4,477 clips of the 562 signs (sweep 1: 24 train / 4 val / 8 test clips a sign) | 76.4% right first guess, 94.4% in the top 5 |
| **Words as the app reads them** (both ASL models running, threshold 0.95) | The same clips read as the camera would (`sign-eval clips`) | **Answers 45.3% of signs (the rest show "?") and is right on 92.1% of those it answers** |
| Words, word model alone | The same clips | Threshold off: 71.7% right (the stretch finder finds no sign in 1.5% of PopSign's game clips and splits 5.5% in two); threshold on: 44.4% answered, 93.8% right when answered |
| With the 0.95 threshold, words it was never taught | 3 folds, each holding out a tenth of the words (12,088 taught and 1,343 never-taught test clips) | Taught signs: 43% answered, 96.4% right when answered; never-taught signs wrongly given a word 9.2% of the time |
| Finger-spelling, whole clip (Python) | FSboard's 15 test signers, 600 phrases (addresses, phone numbers, web addresses, names) | 7.2% of characters wrong |
| **Finger-spelling as the app reads it** | The same 600 phrases (`sign-eval clips`, both ASL models) | **11.7% of characters wrong, 48.2% of phrases exactly right**; most of the rest of the gap to 7.2% is the 6% of phrases cut into more than one stretch at a pause |

When a stretch counts as finger-spelling was tuned on the validation signers only (PopSign val for signs wrongly read
as spelling, FSboard val for spelling read as signs). A stretch is now read by the spelling model when one hand is up
and its wrist travels up to 1.5 body sizes (was 0.6: a long phrase drifts across as it is spelled, so a fifth of
FSboard's phrases never reached the spelling model and showed "?"); the spelling then wins only if it lasts at least
1 second and is at least 85% sure (was 0.6 s and 50%). On the test signers that took finger-spelling from 33.4% to
11.7% of characters wrong (37.8% to 48.2% of phrases exactly right), ASL words from 48.8% answered / 85.3% right to
45.3% / 92.1%, and left ISL unchanged (78.9% answered / 98.4% right; built streams 7.5% word error rate).

What ASL can't read: signs outside PopSign's 562 (a vocabulary chosen for a children's game, so many everyday
words are missing); sentences (no ASL sentence model: each stretch is one sign); facial grammar; and it was trained
on phone videos held at arm's length, not a laptop camera, so expect less on your own camera. More data helps only
so much: see the learning curve in Tools/signs/README.md when it's measured.

### Why it doesn't carry over to other signers yet (round 7 findings)

- **INCLUDE has about 26 signers, not a handful, and its official split mixes them.** Each signer signs a word about
  three times, so a test clip's signer is in training. The camera's file numbers and where the body sits in the
  picture split the 4,280 clips into 56 recording sessions; one frame from each, looked at by eye, named 26 people
  (sessions that might be one person were merged, so a held-out signer can't leak back in). On signers it never saw,
  the word model gets 69.6%, against 96.9% on the shared split.
- **Changing the person while training helps a little.** Training with made-up changes of the person rather than the
  sign (Tools/signs `--person-changes`: each bone a little longer or shorter, each hand turned up to 20 degrees about
  its wrist, the camera a little higher or lower, uneven speed) raised unseen-signer accuracy to 71.9% (+2.3 points,
  better for all 4 held-out signers). Leaving each change out in turn: the hand turn helps most (without it 70.4%),
  then the camera height (70.9%); bone lengths and uneven speed don't help (without them 72.9% and 72.6%). Those
  two alone (`--person-changes hand_turn,perspective`) give the best: 72.6% right first guess, 90.9% in the top 5
  (+3.0 points, better for all 4 signers). A smaller model (width 128) with stronger dropout did worse (67.1%; with the
  changes 68.6%). One seed each, so differences of a point or two are within noise.
- **ISL-CSLTR's signers mostly use other signs.** Its "single-sign" clips are whole sentences named after a key word
  (it has no word-level videos, only still photos), so the word model was asked to find the word inside the sentence.
  A word of the sentence comes top somewhere in 26% of cases (4% for words not in it); pointing signs (I, you, he)
  are at chance. Even the stretch that looks most like the word sits far from INCLUDE's clips of it (median cosine
  distance 0.82, against 0.10 for INCLUDE's own test clips and 0.52 to the nearest other word). By eye: BEAUTIFUL is
  a hand circling the face in INCLUDE and an open hand raised high in CSLTR; COLD is two shivering fists in INCLUDE
  and isn't shivered in CSLTR; HAPPY is two hands brushing up the chest in INCLUDE and one hand at the chest and chin
  in CSLTR. ISL has regional variants; CSLTR isn't trained on, since it would teach two signs for one word.
- **It isn't the camera picture or the rests.** CSLTR's 1080p landmarks are as good as INCLUDE's (a raised hand is
  found in 78% of frames, INCLUDE 69%); its 240x320 phone videos are weaker (51%), and upscaling them 4x before Vision
  finds more hands (60% → 67% of raised-wrist frames on 6 clips) with under a third of the jitter. Cutting INCLUDE's clips to their signing part
  (no rise from rest, no drop back) still reads 94.5%.

### Tried, not shipped: ISL word model trained with hand turns and camera height (November 2026)

The `--person-changes hand_turn,perspective` recipe reads new people better (leave-one-signer-out above), so the full
ISL word model was retrained with it (same data, 200 epochs, threshold from the same 3 held-out-word folds) and
compared with the shipped one on every row. It is not shipped: it is more confident on signs it was never taught, so
its threshold rule (never-taught signs wrongly given a word at most 10% of the time) needs 0.97 instead of 0.95, and
there it answers far fewer signs.

| Row | Shipped | Retrained |
| --- | --- | --- |
| Same-signer test, whole clip (813 clips) | 96.9% / 99.5% top-5 | 96.9% / 99.4% |
| Unseen signers, leave-one-signer-out (4 signers, 3 seeds) | 70.8% ± 1.2 | 72.6% ± 0.5 |
| App pipeline, threshold off (815 clips) | 95.3% | 95.6% |
| Threshold chosen | 0.95 | 0.97 |
| App pipeline with its threshold | 78.9% answered, 98.4% right | **57.3% answered**, 98.7% right |
| Held-out-word folds at that threshold | taught answered 80.2%, never-taught wrongly answered 8.8% | 67.1%, 6.0% |
| At 0.95 for both | never-taught wrongly answered 8.8% | 13.1% (over the 10% rule) |
| Built streams word error rate | 7.5% | 7.7% |

What might make it shippable: training with "not a sign" examples, or calibrating on never-taught signs, so the gain
on new people doesn't cost the "not sure" behaviour.

### What it can't read

- Signers it hasn't learned from, reliably (above). Expect "?".
- Words outside INCLUDE's 261, and finger-spelling on the move (the letter model reads still shapes).
- Facial grammar (mouth, brows) and where a sign is placed in space: only hands and body are read.
- Fluent signing that runs signs together the way native signers do; it reads short runs best with a rest after them.
- ASL, until an update brings its models.

## Measuring it again

```bash
cd Packages/ClickyCore
swift run -c release fingerspell-eval asl <folder of letter folders>       # built-in ASL letters
swift run -c release fingerspell-eval teach <folder> 5                      # teach 5 per sign, read the rest
swift run -c release fingerspell-eval shapes <folder>                       # each sign's middle shape, as Swift
```

## Pick a guess (December 2026)

When Sign to text isn't sure of a line, nothing is sent: the panel asks first (guess and ask, ClickyCore
`SignLanguage/SignGuessAsking.swift`). When one sign alone is in doubt and the reader has two or more plausible
words for it, the question shows them as up to three numbered guesses, likeliest first ("Open …?" then
`1 safari` `2 sarah` `3 sorry`; `SignGuessPicking.swift`). A click, keys 1 / 2 / 3, Return or a held thumbs up
(the first guess) sends that line with the pick as a plain word, marked as confirmed and kept as a correction with the
guesses shown; Escape, a held thumbs down or Sign again sends nothing. The keys work only while the question shows,
and the thumbs are the question's own hold, so quick commands and signing read as before. Two or more unsure signs
keep the yes/no question that offers whole readings. A guess shows from 0.05 likely (the read word always). Measured
with `sign-eval ask` (the shipped gate, 2 Dec 2026; "right" is the signed word among the guesses shown):

| Set | Clips | Asked | Row shows (of asked) | Guesses shown | Right first (of rows) | Right among shown (of rows) | Right among shown (of asked) |
|---|---|---|---|---|---|---|---|
| ASL strangers, tuning | 115 | 76.5% | 63.6% | 2.43 | 26.8% | 39.3% | 25.0% |
| ISL strangers, tuning | 12 | 75.0% | 66.7% | 2.83 | 33.3% | 50.0% | 33.3% |
| PopSign test (500) | 500 | 52.2% | 63.6% | 2.42 | 49.4% | 75.9% | 48.3% |
| INCLUDE test | 815 | 21.2% | 43.4% | 2.12 | 73.3% | 97.3% | 42.2% |
| ASL never-taught | 6 | 100% | 66.7% | 2.25 | 0% | 0% | 0% |
| ISL never-taught | 5 | 80.0% | 25.0% | 3.00 | 0% | 0% | 0% |

At a 0.12 bar the row showed on about half as many asked clips (PopSign right among shown, of asked: 28.4%; ASL
strangers 11.4%) with the same share right per row. For never-taught signs every row is wrong, as it should be, and
the person dismisses it; nothing is sent. The stranger and never-taught sets are small (12, 6 and 5 clips), so read
those rows as rough. Asked clips the row doesn't cover keep the yes/no question (one guess, or two unsure signs).

## Hand quick commands (December 2026)

Twelve easy one-hand gestures for what is hard to sign, on in Sign to text (beside the signing) and in Hand shortcuts
(Settings › Accessibility › Quick commands; each can be turned off or given another gesture). Rule based, no model:
ClickyCore `HandSigns/HandQuickCommands.swift` (shapes, timing, the book of gestures), `HandQuickCommandActions.swift`
(what each does in context, and how it waits on Vello's action tiers); the app's side is
`leanring-buddy/HandSigns/HandQuickCommandRunner.swift`.

| Command | Gesture (plain words) | Hold |
|---|---|---|
| Click (where the pointer is) | Squeeze: open hand held still, then close it into a fist | open 0.6 s, fist 0.7 s |
| Double click | Squeeze twice: open, fist, open, fist | |
| Type to Vello (opens Vello's chat) | One finger pointing to your right | 1.0 s |
| Scroll up / down (repeats while held) | One finger pointing up / down | 1.0 s, then every 0.6 s |
| Switch app (back to the last one) | Fist with the thumb pointing to your right | 1.0 s |
| Back (⌘[) | Fist with the thumb pointing to your left | 1.0 s |
| Close (⌘W) | Open hand, fingers pointing down | 1.2 s |
| No / undo | Thumb down: no to what Vello asks, else take back the last signed word, else ⌘Z | 1.2 s |
| Yes / send | Thumb up: yes to what Vello asks, else send the signed line | 1.5 s |
| Stop (like Esc), only while there is something to stop | Fist | 1.2 s |
| Listen / done | Open hand, fingers up (starts a hands-free session; again ends it) | 1.6 s (waits for a squeeze) |

Every gesture needs one hand only in the picture, held still (the hand may drift a third of a palm), and fires once per
hold (scrolling repeats); nothing fires for a second after a command. Whole-hand shapes and the thumb went to the commands
used most, for people with little finger control; pointing one finger is used only for scrolling and Type to Vello.

Safety: click and double click are judged on the element really under the pointer, keys on the app in front (and its
focused element), switch app on the app it goes to, all by `ActionTierClassifier`: free runs, countdown waits 1.5 s
(any gesture, a fist or the pointer moving cancels), confirm (Send, Delete, Buy …) waits for a thumb up held after the
question, refused (password and payment fields, Vello's own panels, keychain prompts) is said on the panel. Nothing fires
while Vello is being taught signs. In Sign to text, signs that started from 1 s before the gesture are taken off the line.

### False triggers while people sign normally

`swift run -c release quick-command-eval --name <set> --manifest <manifest.csv> --clips <folder> [--split test] [--sample N]`
feeds landmark clips through the same detector, with hands built the way Sign to text builds them; every fire is a false
trigger. Fires per minute of clip (count), defaults as shipped. The hold for stop (1.2 s), yes / send (1.5 s) and the
squeeze's fist (0.7 s) were tuned on FSboard test; FSboard val and a train sample were not looked at while tuning.

| Command | PopSign test (2000 clips, 92 min) | INCLUDE test (35 min) | INCLUDE val (15 min) | FSboard test, tuned on (68 min) | FSboard val (62 min) | FSboard train sample (113 min) | FSboard Apple (23 min) | ASL strangers (7 min) | ISL strangers (1.5 min) | All (419 min) |
|---|---|---|---|---|---|---|---|---|---|---|
| Click | 0 | 0 | 0 | 0 | 0.02 (1) | 0.01 (1) | 0 | 0 | 0 | 0.005 (2) |
| Double click | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| Type to Vello | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| Scroll up | 0.05 (5) | 0 | 0 | 0.04 (3) | 0.03 (2) | 0.04 (5) | 0 | 0.14 (1) | 0 | 0.038 (16) |
| Scroll down | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| Switch app | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| Back | 0.02 (2) | 0.03 (1) | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0.007 (3) |
| Close | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| No / undo | 0 | 0 | 0.07 (1) | 0 | 0 | 0 | 0 | 0 | 0 | 0.002 (1) |
| Yes / send | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0.14 (1) | 0 | 0.002 (1) |
| Stop | 0.03 (3) | 0 | 0 | 0.22 (15) | 0.10 (6) | 0.23 (26) | 0.26 (6) | 0 | 0 | 0.134 (56) |
| Listen / done | 0 | 0 | 0 | 0.04 (3) | 0.02 (1) | 0.03 (3) | 0 | 0.14 (1) | 0 | 0.019 (8) |
| Anything | 0.11 (10) | 0.03 (1) | 0.07 (1) | 0.31 (21) | 0.16 (10) | 0.31 (35) | 0.26 (6) | 0.43 (3) | 0 | 0.208 (87) |

(The tiny never-taught stranger sets, 0.3 and 1.6 minutes, had no fires.) Finger-spelling is the hard case: a fist held
still is a common letter, so stop fired about once every four minutes of continuous finger-spelling (it was 0.9 a minute
at a 0.8 s hold). So a fist now counts as stop only while there is something to stop: Vello speaking, thinking or doing
steps, or a question waiting (`HandQuickCommandSituation.hasSomethingToStop`). The clips above were measured with
nothing running, the normal state while someone signs a line: under that rule stop fires 0 times in all 419 minutes
(Anything: 0.074 a minute, 31 fires). While Vello is busy the stop row above still applies, and there a mistaken stop
only cuts Vello off. Two-handed signing (INCLUDE) almost never fires anything, since a second hand in the picture ends any
hold. Not measured: how often the gestures are caught when meant, on real people at a Mac camera (no recordings yet);
the shapes are read on real hands (thumb up shows in 4 % of FSboard's one-hand frames, a fist in 19 %), and every
gesture fires on made-up hands in the unit tests.

## Wider accessibility (December 2026)

An audit of Settings › Accessibility and the hand sign panel for people who can't speak, can't hear, or can't use
their hands, with what was built the same night and what is left. Sizes: S under 2 hours, M half a day to a day, L
more than a day.

### 1. Someone who can't speak

- **Before:** Speak for me (`HandSignMode.speakForMe`, `HandSignController.run(.speak)`) says the phrase of nine fixed
  hand shapes (`HandSignPhrases`, editable in Settings) through `speechOutputClient.speakText` and shows it big on
  the panel. There was no way to type a line for Vello to say.
- **Built:** Type to speak, a section of its own on Settings › Accessibility (`HandSigns/TypeToSpeakViews.swift`):
  type and press Return (or Say) and Vello says it through the same path (`HandSignController.speakTypedWords`),
  shown on the panel while it's up; Save keeps a phrase to say again with one click, Remove takes it off. Accessibility
  mode doesn't need to be on. The phrases are ClickyCore `SpokenPhraseBook` (`HandSigns/TypeToSpeak.swift`, key
  `v5.handSigns.typeToSpeak.phrases`): six starting phrases until something is saved, no duplicates in any case or
  spacing, at most 40 (a full book refuses instead of dropping one), a typed line cut to 400 characters
  (`TypedSpeech`). Tests: `TypeToSpeakTests` (no test plays sound).
- **Left:** Type to speak on the hand sign panel or the menu bar panel, so it's reachable without opening Settings
  (S-M, 2-4 h; the panel never takes the keyboard today, so it needs the same key-taking as the yes/no question).
  A global shortcut that opens a type-to-speak box over any app (M, 4-6 h). Saying a typed line into a call, so the
  person on the call hears it (M, 4 h: `TheoCallSession` would need to play it as the owner, not Vello).

### 2. Someone who can't hear

- **Before:** a line to Vello's chat is answered in the chat window as text (which may be closed); on a call
  (`TheoCallController`) the answer is spoken and written in the call window's transcript at 14 pt; sent to Pointer
  Assistant it is spoken with the caption bubble by the pointer (`CaptionBubbleLayer`), which goes when the voice
  ends. The panel itself only said "To Vello: …".
- **Built:** Vello's answer now replaces "To Vello: …" on the panel's last line, from Vello's chat or the call
  (`HandSignController.showVelloChatAnswerOnThePanel` / `showCallAnswerOnThePanel`, until the next line is sent),
  made readable by ClickyCore `VelloAnswerOnPanel` (control lines such as `[CLICKY: …]` and markdown marks out, one
  line, cut at a word at 220 characters). Tests: `VelloAnswerOnPanelTests`.
- **Left:** In Sign to text and Spell to text that last line is small (12 pt, two lines); a big answer area on the
  panel that grows the panel (M, 3-4 h, touches `HandSignPanel.swift`'s layout and heights, so after the guess UI
  work lands). Pointer Assistant's spoken answers mirrored to the panel too (S, 1-2 h: `captionState` or
  `lastAnswerText`). A "captions stay" setting so caption bubbles don't vanish with the voice (M). A visual flash
  for Vello's spoken prompts and countdown confirms, which today rely on hearing "yes?" (M).

### 3. Someone who can't use their hands

- **Before:** voice reaches Pointer Assistant (push-to-talk needs a key; the wake word and hands-free session don't),
  whose fixed commands are `HandsFreeVoiceCommand` (wait, go, capture, slower, faster, clear, copy that, done) and
  `WakeListeningCommand`; anything else is asked of the brain, which can click through Settings with countdowns.
  Nothing spoken turned Accessibility mode or its modes on or off.
- **Built:** ClickyCore `AccessibilityVoiceCommand` (`HandSigns/AccessibilityVoiceCommands.swift`), checked in
  `CompanionManager`'s turn before the brain: "start sign to text", "switch to spell to text", "turn on speak for
  me", "hand shortcuts on", "turn on accessibility mode", "stop hand signs", "accessibility mode off". Whole words
  only and the verb is required, so "sign to text" alone or "how do I start sign to text" still goes to Pointer
  Assistant. The answer is shown and, when the turn speaks, said. The Settings switch now follows the controller
  (`HandSignController.isSwitchedOn`), so it also shows the panel's close button and a spoken stop. Tests:
  `AccessibilityVoiceCommandTests`.
- **Left:** The same commands on a call with Vello (S, 1-2 h: `TheoCallSession` has its own word checks). Spoken
  Send / Undo / Clear for Sign to text and Spell to text, and "type to speak <words>" (S, 2 h each). Choosing the sign
  language and where lines go by voice (S). Quick commands already cover click, scroll and back with one hand.

### 4. VoiceOver and keyboard

- **Fixed (labels only, nothing moves):** panel: camera picture and close buttons were read as their symbol names,
  the header emoji and the sign chip's emoji were read, the camera-on dot had no label, the four mode buttons and
  ASL / ISL didn't say which was chosen (now `.isSelected`), an unclear "?" chip now says "Unclear sign", the
  signing dot and its word read as one. Settings: both "Send to" pickers are now "Spell to text: send to" and "Sign to
  text: send to", the send-by-itself stepper has a label and value, the teach field, each sign's phrase field, Forget
  and Delete say which sign they are for, emoji are hidden. The quick-commands strip's hand icon is hidden.
- **Left:** The panel can't be reached by keyboard: it never takes focus (on purpose, so typing into the app in
  front isn't broken). A shortcut that gives it the keyboard with Tab between its buttons and Esc to give it back
  (M, 4-6 h). VoiceOver announcements when a sign is read or an answer arrives (`AccessibilityNotification
  .Announcement`, S, 1-2 h). The camera picture has no description beyond the chip (S). An audit of the rest of
  Settings and the call window with VoiceOver running on a real Mac (M, half a day; this audit was from the code).

## Data and credits

The models were trained on (and ISL-CSLTR is used only to measure), each under CC BY 4.0:

- **INCLUDE** (ISL words): Advaith Sridhar, Rohith Gandhi Ganesan, Pratyush Kumar, Mitesh Khapra. 2020. *INCLUDE: A
  Large Scale Dataset for Indian Sign Language Recognition.* Proceedings of the 28th ACM International Conference on
  Multimedia. doi:10.1145/3394171.3413528. Data: Zenodo, doi:10.5281/zenodo.4010759. CC BY 4.0.
- **ISL-CSLTR** (measuring only, never training): Elakkiya R, Natarajan B. 2021. *ISL-CSLTR: Indian Sign Language
  Dataset for Continuous Sign Language Translation and Recognition.* Mendeley Data, V1, doi:10.17632/kcmpdxky7p.1.
  CC BY 4.0.
- **ISLAN** (ISL letters): Elakkiya R, Rajalakshmi E. 2021. *ISLAN.* Mendeley Data, V1, doi:10.17632/rc349j45m5.1.
  CC BY 4.0.
- **Multimodal ISL alphabet set** (ISL letters): Sarthak Hambir, Atharva Khandagale, Joel Santosh, Varad Gaikwad,
  Rutuja Kadam, Ved Mishra, Gagandeep Kaur, Grishma Y. Bobhate, Ghanshyam Tejani, David Bassir. 2026. *A Multimodal
  Indian Sign Language Dataset for English and Marathi Alphabet Signs and Numerical Digits with Pose and Skin
  Segmentation Representations.* Mendeley Data, V2, doi:10.17632/2tj6c7pzfk.2. CC BY 4.0.
- **PopSign ASL v2.1** (ASL words): Georgia Tech and Google; described in *PopSign ASL v1.0: An Isolated American Sign
  Language Dataset Collected via Smartphones* (Thad Starner et al., NeurIPS 2023 Datasets and Benchmarks; full author
  list not re-checked here). Data: signdata.cc.gatech.edu/data/popsign_v2_1, CC BY 4.0 as stated there when it was
  downloaded (November 2026).
- **FSboard** (ASL finger-spelling): Manfred Georg, Garrett Tanzer, Saad Hassan, Maximus Shengelia, Esha Uboweja, Sam
  Sepah, Sean Forbes, Thad Starner. 2024. *FSboard: Over 3 million characters of ASL fingerspelling collected via
  smartphones.* arXiv:2407.15806. Data: signdata.cc.gatech.edu/data/fsboard (also kaggle.com/datasets/googleai/fsboard),
  CC BY 4.0 as stated where it was downloaded (November 2026).
