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

- `SignWordsISL`: 261 ISL words from INCLUDE, with a "not sure" threshold of 0.95; since December 2026 the model
  trained for laptop framing (see "Real use at a Mac camera" below).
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

## Real use at a Mac camera (December 2026)

Owner's report: Sign to text "doesn't work for me at all". Nobody had tested it at a real camera, so before changing
anything we measured why, then fixed what the numbers pointed at. This Mac Studio has no camera, so every number here
is from landmark files (Apple Vision, the app's own reader through `sign-eval`); what still needs a person at a real
camera is listed at the end. Working data (never committed) lives in `~/sign-data/access/`.

**Stranger set.** Dictionary videos of people the models never saw (the 29 Nov net-test picks plus the other
in-vocabulary dictionary videos, about 0.5 GB), split once by seed 20261202 into a tuning half and a final half
before any tuning: ASL 115 tuning / 88 final clips, ISL 12 / 8, plus never-taught signs (ASL 6 / 2, ISL 5 / 3). The
ISL halves are tiny: one clip moves a row 8-12 points.

### Why it failed (Phase 1)

"Right overall" = the reader answered with the right word (it may also answer nothing, "?", or two signs). Variants
are made from the same clips: `laptop-*` crops each landmark file to a 640 × 480 head-and-chest picture the way a
person sits at a MacBook (tight, loose, sitting back), `mirror` flips it, `fps15`/`fps10` drop frames evenly, `gaps`
drops bursts of 150-400 ms the way a dim room does, `hold` holds the last sign 2.5 s.

| Row (right overall) | INCLUDE test, 815 (ISL) | PopSign test signers, 500 (ASL) | Strangers ASL, 115 | Strangers ISL, 12 |
| --- | --- | --- | --- | --- |
| base | 77.7% | 40.4% | 13.0% | 16.7% |
| mirror | 78.0% | 39.2% | 13.0% | 16.7% |
| fps15 / fps10 | 74.8% / 74.8% | 38.0% / 34.8% | 13.0% / 13.0% | 16.7% / 16.7% |
| gaps | 57.1% | 28.6% | 9.6% | 16.7% |
| hold | 77.2% | 23.0% (12% read as 2 signs) | 10.4% (47.8% as 2+) | 8.3% (58% as 2+) |
| laptop tight / loose / back | **3.7% / 3.3% / 8.0%** | 32.3% / 30.5% / 31.9% | | |

Signs made with no rest between them (100 built streams of 2-5 clips): word error rate 94.4% PopSign, 93.9%
strangers ASL, 98.3% INCLUDE with the word model alone (8.6% with the ISL sentence model).

What that showed:
- **Framing was the big one for ISL.** INCLUDE films people full body, so the ISL word model leaned on hips and
  elbows; a laptop's picture cuts them off and shows the hands in under a third of frames. Bucketing every clip by the
  share of frames with a hand seen: ISL clips with hands in 70%+ of frames read 64-79% right, below that 2-8%; ASL
  held 25-38% in every bucket. Room below the shoulders, in shoulder widths: INCLUDE 2.3-3.1, PopSign phones
  0.64-1.30, laptop tight 0.38 / loose 0.57 / back 1.21, strangers ASL about 1.28, ISL about 1.61.
- **Mirroring is not a bug**: every training source and the Mac camera path are unmirrored (only the preview is
  mirrored), and the mirror rows match base.
- **Holding the last sign** split it into two signs; **no rests** ran signs into one unclear sign.
- **Dropped frames**: evenly dropped frames cost little (25% random drops score the base 77.7%); bursts that lose
  part of the sign cost 10-20 points.
- Final half, before any fix: strangers ASL 5.7% right overall (88 clips), ISL 0 of 8.
- **The app reads like `sign-eval`.** Fed through the Debug app's own live reader (`handSigns signsFeed`, test profile,
  muted, 2 Dec, after every fix below), 6 INCLUDE and 6 PopSign clips gave the same answers as `sign-eval clips` on the
  same clips (5 of 6 and 2 of 6 right).

### What changed, with its numbers

**Camera picture (pure logic in ClickyCore, tested; the camera itself untested here).**
- `SignCameraFormatChoice` picks the camera format that shows the most of the sensor's height, then width, at 24+
  frames a second, at the fewest pixels 640 or more across (macOS gives no field of view, so a format is judged by
  shape against the largest one). `HandSignCamera` sets it after configuring the session (the VGA preset stays the
  fallback) and turns Center Stage off while signing, putting the person's setting back after
  (`SignCameraFormatChoiceTests`, 4).
- `SignCameraFramingAdvisor` gives one plain line at a time, after a problem lasts 1 s and kept up 2.5 s: too dark,
  can't see you, move back (less than 0.6 shoulder widths of room below the shoulders), hands keep leaving the
  picture (hands in under 70% of the frames while signing), arms but no hands, off to the side, slow camera (under 12
  frames a second) (`SignCameraFramingTests`, 8). Measured with `sign-eval framing`: "move back" shows on 100% of
  INCLUDE laptop-tight, 85.6% laptop-loose and 2.1% laptop-back pictures, 99.4% / 90.6% / 11.2% for PopSign, 1.2%
  of INCLUDE full-body clips, 2.8% of PopSign phone clips and none of the strangers; any line at all shows on 13.6%
  of PopSign clips (hands leave the picture 9.6%) and on 15.7% of stranger ASL and 58.3% of stranger ISL clips (hands
  not seen).
- The first-run tips now say: sit about an arm's length back so the camera sees your hands down to your waist; tilt
  the screen down a little if your hands leave the picture; one sign at a time; rest your hands between signs.

**The reader (`SignStretches.swift`, new `SignRuns.swift`).**
- A pose held still at the end of a stretch keeps at most 0.15 s of the hold, and a stretch in which no hand was
  ever seen is dropped.
- A stretch that isn't one sure word, isn't finger-spelling and wasn't read by the sentence model is cut at the
  slowest hand moments and read piece by piece by the word model at its own threshold (dynamic programming over
  0.4-3.2 s pieces; 2+ signs needed). Never while teaching.
- Bursts of lost frames are not fixed: the lost frames carried part of the sign, and every way of filling them in
  was within 1.6 points or worse. The slow-camera line is the answer there.

| Row | Before | After |
| --- | --- | --- |
| PopSign hold, right overall | 23.0% | 36.8% |
| Strangers ASL hold | 10.4% (47.8% as 2+) | 13.9% (14.8% as 2+) |
| Strangers ISL hold | 8.3% (58% as 2+) | 16.7% (25% as 2+) |
| PopSign streams, word error rate | 94.4% (29 words read) | 62.8% (188 read, 142 right) |
| INCLUDE streams, word model alone | 98.3% | 29.7% |
| Strangers ASL streams | 93.9% | 88.1% |
| Plain clip rows | INCLUDE 77.7, PopSign 40.4, strangers ASL 13.0 | unchanged |

Never-taught signs (streams made only of them; share of signs given a word): stranger ASL 8.6%, INCLUDE read as ASL
8.6%, PopSign read as ISL by the word model 0.8%.

**The ISL sentence model's bar (0.7 → 0.93).** At 0.7 it put a word on 33-43% of signs in streams made only of signs
it never learned (and up to 78% on the 5 never-taught stranger clips). 0.93 is the lowest bar where never-taught
validation streams (PopSign validation clips read as ISL, 3 seeds × 100 streams) got a word on at most 10% of signs;
a word under it stays on the line as an unsure sign that keeps its guess. Test sets, 3 seeds:

| | Bar 0.7 | Bar 0.93 |
| --- | --- | --- |
| INCLUDE test streams, word error rate | 6.5-8.7% | 13.7-16.9% |
| Words read / right of those | about 330 / 97% | about 300 / 99% |
| Strangers ISL streams, word error rate | 82-88% | 88-95% |
| Never-taught (PopSign read as ISL), signs given a word | 33.5-43.1% | 8.5-14.0% |
| Never-taught strangers (5 clips), signs given a word | 67.5-78.2% | 38.3-45.1% |

The test draw reads 1-4 points over 10% on two of three seeds; the bar was not refitted on test.

**The ISL word model, retrained for laptop framing.** Training augmentations in `Tools/signs/signs/augment.py`
(all off unless asked for): `framing` (4:3 or 3:4 crops 1.5-3 shoulder widths wide, re-measured in the crop),
`hold`, `gaps` (bursts of lost frames brought back to 30 a second with the app's own rule), `lower_body` (hips always
hidden, each elbow with chance 0.7, each body wrist 0.5). Ship rule: laptop and dark-room rows count as much as the
dataset rows; ship if laptop crops go from about 8% to something useful even if the full-body row loses up to 3
points, with never-taught signs at most 10% at a re-fitted threshold. Shipped: `words-isl-include-cam-lb`
(2,849,827 parameters, threshold 0.95 from held-out words).

| Row (right overall, `sign-eval`) | Shipped before | Camera only (not shipped) | Camera + lower body (ships) |
| --- | --- | --- | --- |
| base | 77.7% | 82.3% | 76.4% |
| mirror | 78.0% | 82.5% | 74.8% |
| fps15 / fps10 | 74.8% | 80.0% | 74.4% |
| hold | 77.2% | 82.3% | 76.4% |
| gaps | 57.1% | 69.3% | 61.3% |
| laptop tight / loose / back | 3.7 / 3.3 / 8.0% | 48.5 / 56.4 / 71.7% | **45.6 / 51.3 / 63.7%** |
| Never-taught wrongly answered (folds) | 8.8% | 9.6% | 8.4% |
| Python test top-1 / top-5 | 96.9 / 99.5% | 97.4 / 99.5% | 96.6 / 99.5% |
| Strangers ISL (12 clips) | 16.7% | 16.7% | 16.7% |

The camera-only model scores higher but still leans on hips and elbows: with them hidden its laptop-loose row falls
52.9% → 26.3% and base 79.0% → 34.8%, while the shipped one barely moves (51.5% → 50.8%, 76.3% → 71.0%). A real
camera's body pose can report or drop those points unpredictably, so the one that doesn't need them ships. Its mirror
row is 3.2 points under the old model.

ASL was retrained the same way (`words-asl-popsign-s1-cam`: framing, hold, gaps; 2,927,184 parameters) and **does not
ship**. At the shipped 0.95 threshold, with tonight's reader, against the shipped model: PopSign base 40.4 → 38.8%,
fps15 / fps10 38.0 / 34.8 → 36.0 / 32.6%, hold 36.8 → 38.2%, laptop tight / loose / back 32.3 / 30.5 / 31.9 → 30.7 /
31.7 / 33.5% (PopSign's phone pictures already leave room for the hands, so framing had little to give), strangers ASL
13.0 → 15.7% (3 clips of 115), PopSign streams 62.8-65.1 → 66.3-67.2% word error rate, and the never-taught stranger
clips went from 0 to 2 of 6 answered wrongly. Mixed, not clearly better, so the shipped ASL model stays. (Its own
threshold folds were still running at the decision; a wider ISL model, 6,240,675 parameters, also unfinished.)

**Teach your own signs** (ClickyCore `SignTaughtSigns.swift`, `SignTaughtSignReading.swift`; the app's
`SignCommandTeaching.swift`). A person signs a word 3 times; it is stored as the word model's description vector plus
the hand motion (per profile, landmarks-derived only), and read by description and time-warped motion together
("ratio product", leave-one-signer-out bars at 10% untaught accepted). Measured on signs the model never learned
(`Tools/signs/studio/teach`): description alone 81.2% right at 9.9% untaught; with motion, 3 examples of 20 signs
87.6% at 10.1% and of 50 signs 93.4% at 9.9% (Indian signs, ASL encoder, 9 signers). 5 examples could not be
measured (2 signers had enough). With the retrained ISL encoder, never-learned signs for ISL users went 40.0 → 50.5%
(20 signs, 1 example). The log-fit bar overshot past 20 signs (11-19% untaught accepted at 35-50 signs, on every
encoder), so it is held at 0.55 from 18 signs: every measured case is then at 4.8-9.9% untaught (86 in 100 right for
3 examples of 20 Indian signs under the ASL encoder, 48 for 1 example of 20 American signs under the ISL encoder). The close-call offer almost never fires for ISL (its own 10% bar would be about 0.30-0.38 against 0.13).
Which model's description should a taught sign use? Like for like, on signs each encoder never learned (the threshold
folds' models, each holding out 26 words; `Tools/signs/studio/teach/teach3.py`), the encoder of the language that is
set wins both ways: INCLUDE signs, 5 signs, 1 example, at the leave-one-signer-out bar: ISL encoder 96.0%, ASL encoder
86.4%, the two joined 94.5%; PopSign signs, 20 signs, 1 example: ASL encoder 74.5%, ISL encoder 64.4%, joined 72.2%.
So taught signs keep the set language's encoder (the "48" earlier was American signs under the Indian setting, one
example each, not a weak encoder). At the shipped bars: Indian signs set, 5 Indian signs taught 3 times, 97.6% right
(91.9% taught once) with 1.2-1.4% untaught taken; American signs set, 20 American signs taught once, 68.4% with 4.4%;
untaught accepted at most 6% in every case. Caveat: the ISL fold models had seen the same INCLUDE signers on other
words. The Settings line gives these. The Teach Vello your commands walk-through goes through 20 commands, 3 times
each, and says that more examples and more taught signs make Vello surer. Tests: `SignTaughtSignsTests`.

*Small books (2 Dec 2026).* With 3 taught signs an untaught "pocket" was read as the taught "white": the clear-cut
test is relative (nearest against next nearest), so a stretch far from every taught sign can still look clear-cut.
`Tools/signs/studio/teach/teach4.py` measured it (INCLUDE signers read with the ASL encoder, so every sign is one the
model never learned; numbers on disk, CPU only): today's rule let in 12.8-14.8% of untaught signs at 3 taught signs.
A clear read now also needs the chosen sign's description distance at or under
`SignTaughtSignBars.nearestDescriptionBar`: 0.33 under 5 signs, 0.40 from 5 to 9, each 0.0273 × ln(examples) lower
(0.30 / 0.37 at 3 examples), none from 10 signs. Checked on fresh episodes (`teach4.py <folder> --fixed`, seed 100):

| Taught signs | Examples each | Right, before | Untaught accepted, before | Right, with the bar | Untaught accepted, with the bar |
| --- | --- | --- | --- | --- | --- |
| 3 | 1 | 83.7% | 12.9% | 77.0% | 8.9% |
| 3 | 3 | 91.4% | 14.8% | 87.3% | 9.9% |
| 4 | 1 | 80.4% | 10.8% | 75.3% | 8.2% |
| 4 | 3 | 88.8% | 10.4% | 84.9% | 7.9% |
| 5 | 1 | 78.7% | 7.9% | 76.9% | 7.4% |
| 5 | 3 | 86.4% | 8.9% | 85.8% | 8.2% |
| 7 | 1 | 78.7% | 8.0% | 77.0% | 7.4% |
| 7 | 3 | 86.8% | 10.8% | 86.5% | 9.7% |
| 10 | 1 | 79.1% | 8.7% | 79.1% | 8.7% |
| 10 | 3 | 86.7% | 10.1% | 86.7% | 10.1% |

The worst single signer still had 13-27% untaught accepted at 3-7 signs (averages above are over signers). The taught
"this" of the 2 Dec test (INCLUDE signer T's "sick") was missed before this change too; it needs more examples or a
person at a camera to check.

**Guess and ask** (ClickyCore `SignGuessAsking.swift`, `SignCorrections.swift`, `Prompt/SignedLinePromptSection.swift`;
the app's `SignGuessAsker.swift`). A line the reader wasn't sure of becomes a yes/no question on the panel (Return /
thumbs up yes, Escape / thumbs down shows the next guess, Sign again) before it goes anywhere (when exactly one sign
is in doubt, the pick row below shows up to 4 guesses instead); every answer is kept as
a correction in the signer's own data folder (newest 2,000 per language). A yes on a taught sign's close call teaches
it. Vello's brain is told a line was signed (the person may not hear, may be unsure) and that "this", "that" and
"here" mean what the pointer is on. Measured with `sign-eval ask` (settings for the top guess and the gap made no
difference):

| Set | Sent right alone | Sent wrong | Asked | Right in the end |
| --- | --- | --- | --- | --- |
| PopSign test, 500 | 39.4% | 3.4% | 53.4% | 77.0% |
| INCLUDE test, 815 | 77.4% | 1.1% | 21.3% | 97.3% |
| Strangers ASL, 115 | 9.6% | 6.1% | 78.3% | 45.2% |
| Strangers ISL, 12 | 16.7% | 8.3% | 75.0% | 41.7% |
| Never-taught strangers (6 + 5) | 0 | 0 | 80-100% | - |

Tests: `SignGuessAskingTests` (24), `SignedLinePromptSectionTests` (5), `SignedLineEndToEndTests` (4, signed line →
question → answer → the brain's turn, with a stand-in brain; debug-inbox actions `signsTrial`, `signsSend`,
`signsAnswer`, `signsAsk` in the test profile only).

### Final half (run once, at the end, 2 Dec 2026)

The stranger halves kept aside since the split, read with everything above merged (`~/sign-data/access/final_half.sh`;
"right in the end" counts a line sent right alone or picked right when asked):

| Set | Before tonight: right overall | Now: right overall alone | Sent wrong | Asked | Right in the end (with the question) | Pick row: right among the guesses shown |
| --- | --- | --- | --- | --- | --- | --- |
| Strangers ASL, 88 clips | 5.7% | 5.7% | 4.5% | 81.8% | **40.9%** | 42.2% of rows shown (62.5% of asked) |
| Strangers ISL, 8 clips | 0 of 8 | 0 of 8 | 1 of 8 | 7 of 8 | 2 of 8 | 1 of 4 rows |
| Never-taught ASL, 2 clips | 0 answered | 0 answered | 0 | 2 of 2 | - | rows shown, all wrong, nothing sent |
| Never-taught ISL, 3 clips | 1 of 3 answered wrongly | 0 answered | 0 | 3 of 3 | - | - |

So on dictionary videos of people the models never saw, the reader alone still gets about 1 in 17 ASL signs and no ISL
sign right; asking before sending turns that into about 4 in 10 for ASL. These are clean dictionary videos (full
body, studio light), not a laptop camera.

### What still needs a person at a real camera

- That the camera format choice and Center Stage switch-off work on a MacBook camera, and Center Stage comes back.
- That the advice lines appear when they should and not while signing normally.
- That quick-command gestures are caught when meant.
- The teaching walk-through end to end, and Return / Escape answering the question.
- The pick row: keys 1-4 reach the panel and the app in front gets the keyboard back; thumbs pick and dismiss.
- A real nod, shake and 1-4 fingers caught when meant (only false answers were measured), and how the question view
  looks with the hint row and four guesses on the 272 pt panel.
- Whether the brain-worded question helps, and how long it takes to show.
- Type to speak and the spoken mode commands ("start sign to text", "stop hand signs"), with sound on.
- How far the laptop-crop numbers above hold for a real person at a real laptop.

### Model sizes

| Model | Parameters |
| --- | --- |
| SignWordsISL (laptop retrain) | 2,849,827 |
| SignWordsASL | 2,927,184 |
| SignSentencesISL | 3,047,460 |
| SignSpellASL | 2,994,004 |
| SignSpellISL (letters) | 103,940 |

All far under 1 billion; the five together are about 11.9 million.

### Data for the next step

No public ISL set has many signers at a webcam under a licence that allows shipping; for ASL, PopSign (CC BY 4.0,
47 Deaf signers on phone selfie cameras) has about 20 command words (open, close, up, down, yes, no, please, thank
you, ...), roughly 50-60 GB to fetch, not downloaded. Click, scroll, back, next, send, delete, copy and save are in no
shippable set: they need our own consented recordings. Full table: `~/sign-data/access/research-datasets.md`.

### Retraining, 2-3 Dec 2026: what ran, what was measured, what remains

The owner said to start training and downloads himself in the project thread (20:52 UTC, 2 Dec), later asked for ISL
first, stopped ASL for another day, and paused all training at 05:28 IST (3 Dec); ISL ran again 07:52-09:00 IST.
**Nothing from this retraining is in the app yet**: no model in Resources/SignModels changed, and no final half was
opened. Every number below is on tuning halves, held-out signers or dataset rows, never a final half. Scripts:
`Tools/signs/studio/word_models/`, `Tools/signs/signs/train_basics.py`, `Tools/signs/studio/popsign_basics.py`;
run status, checkpoints and resume commands: `~/sign-data/access/train-dec2/STATUS.md`.

**A leak in how ISL was measured.** INCLUDE's own validation and test splits share every identified signer with its
training split (val 322/322, test 763/763 clips), so the ISL validation 94.8% and every "INCLUDE test" row is people
the model has seen. From tonight on, ISL models are chosen only on held-out signers (whole signers left out of
training: leave-one-signer-out K, Q, W, N; validation signers C, X) and the strangers' tuning halves; INCLUDE's own
split is a sanity check only. The shipped recipe on held-out signers (leave-one-signer-out, top-1): K 69.0%, Q 80.9%,
W 80.9%, N 81.7%, pooled 76.9%.

| Step | What ran | Result (tuning-set and held-out numbers) | Ships? |
| --- | --- | --- | --- |
| Careful bars | words 0.98, runs 0.97, fitted on strangers' tuning | 0 wrong lines on 95 ISL strangers (8.4% before), right in the end 41.1 → 44.2%, more questions | **Yes**: "Ask before sending" (default), above |
| T0 | 193 ISL dictionary strangers (already on disk), split before tuning | tuning 83 (merged 95), final 110 (merged 118), unopened | measuring only |
| T1 basics, ISL | basics model on an encoder that never saw K, Q, W, N, X, C (2 seeds averaged), bar 0.99 | held-out K, Q, W, N: 15 of 38 basic clips answered, 0 wrong (word model at a 0-wrong bar: 0 of 38); laptop tight 8 (1 wrong), loose 9 (0); strangers 1 of 5, 0 wrong; never-taught 0/500 + 0/5. Can't read "letter". | No, after the cross-fit (below) |
| T1 basics, ISL, cross-fit | the same recipe on 4 signer groups (encoder and basics model trained without each group; Python tables, 'letter' left out) | no bar gives 0 wrong on the pooled bar-fitting signers (0.99: 1 wrong); held-out at 0.99: 46 of 211 basic clips answered with 2 wrong, and two of the four groups answer no basic word at all. The single-split win (15 of 38, 0 wrong) does not hold across signer groups | No |
| T1 basics, ISL, all signers | same recipe from the shipped encoder | strangers at 0.99: 7 wrong of 11; 0 wrong only at 0.9995: overconfident weights, not the bar | No |
| T1 basics, ASL | head-only and fine-tuned | no better than the word model at equal precision (PopSign test: fine-tuned 10 wrong at 0.99) | No |
| T1 emergency words | 8 ISL emergency words (CC BY 4.0), hands-only clips, with a no-body guard on every class | 6 new words on held-out signers: 34 of 36 right, 0 wrong at 0.90; but hands-only strangers called an emergency word 2.1% (limit 1%) and never-taught INCLUDE signs called computer/doctor 26 times | Not as words Vello may send; "help" can be taught as a person's own sign |
| Emergency words, offer only | the same model's emergency guesses (0.12 or more) only join a question's options; the word model decides what is sent, at the careful bars | right word as option 1: 46 of 48 held-out emergency clips (0 without); other signs shown an emergency word first: held-out signers 1.3% (0.6% without), strangers 1 of 94, PopSign 2/500 (same without); hands-only pictures 4.3-5.0%; sent wrong identical with and without; 5.4 MB, 0.9 ms per asked sign | Candidate for next session, decided together with the basics model (both together would pass 30 MB unless merged) |
| T3 word model, ISL | person changes (bones, hand turn, perspective, time warp, camera turn, speed, hand dropout) + camera changes | strangers tuning-2: wrong sent 8.4 → 6.0%, right word among the options 34 → 50% of rows; at the careful bars equal to shipped; never-taught 10.0% at 0.95, 7.2% at 0.96. Held-out signers (person-change vs today's recipe): K top-1 68.8 vs 69.0%, careful bars 0.3% vs 0% wrong (1 of 384), right in the end 74.2 both; Q top-1 83.9 vs 80.9%, careful bars 0 wrong both, sent right alone 14.0 vs 5.7%, right in the end 87.6 both | Undecided: better on Q, level on K; W and N (3 of 120 passes) decide it |
| T4 | test-time averaging (speeds, mirror) | ISL 78.1% plain vs 77.4-77.9%; ASL +2 points only at the 10% edge; 1 ms per extra call | No |
| T5 | width 384 (6.2M), width 512 (10.9M, 21 MB, 2.8 ms), 3 stages (4.2M, stopped at 92/200) | wider models better on seen signers, worse on strangers (w512 right in the end 34.9 vs 41.0) | No: with this little data, size doesn't help ISL |
| T2, T3 ASL, larger ASL | ASL word run stopped after 1 epoch; sentence run no checkpoint; larger ASL never started | ASL careful bars: 0 wrong not reachable at a livable asking rate (strangers at 0.99: 2.6% wrong with 90% asked) | ASL waits for another day |
| T6a | PopSign basics, CC BY 4.0, 60 GB cap | 1,838 clips landed (yes 704, no 721, please 413; 9.75 GB), then stopped | data kept for the next ASL round |
| T6b | ASL Citizen | not fetched: research-only terms that must be accepted (owner's call) | No |
| New ISL data | ISL emergency words (2.6 GB, 26 signers) and ISLVT sentences (2.8 GB, one signer) | ISLVT not trained on yet (one signer: vocabulary only, never a strangers result) | data kept |

Training volume (frames seen = frames x passes): shipped SignWordsISL 3,112 clips, 237,812 frames, 47.6M frames seen;
shipped SignWordsASL 13,408 clips, 1.08M frames, 108M frames seen. Gradient norms and weight changes are logged per
epoch from commits 7d58eb1 / 084e2b0 on. Weight changes in the ISL basics full fine-tune: the encoder moved 9-11%
(relative L2), growing with depth (7% at the input, 13% in the last block), the head 22-24%.

**What remains, next session:** finish held-out signers W and N with the person-change recipe (they reached 3 of 120
passes) and compare with the shipped recipe; the basics cross-fit pooled to "no" (see the table), so basics stay read through the word model at the careful
bars unless a new recipe holds across signer groups; the emergency "offer only" check if not done; then
open the ISL final halves once for the chosen setup, export with the float16 check, and wire what ships. ASL: resume
the PopSign download (48 GB left of its cap), retrain the word model with the new clips, try one larger ASL model.

<details><summary>The plan as written on 2 Dec, before anything ran</summary>


Everything above was done without training (the owner, 2 Dec: the Studio was busy). Later that evening the owner's
go-ahead to train and to download reached this work only as a relayed quote, and this Mac's safety check refused
starting the training helpers, so none of the following ran: no model was trained, nothing was downloaded, and no
checkpoint exists. The plan, as it would run on this Mac (MPS), each model judged the usual way: the strangers' tuning
halves while working and the final halves once at the end, the dataset rows, laptop-crop and held-sign rows, and
never-taught signs wrongly answered at most 10% with a re-fitted bar; it ships only if clearly better where people use
it and not more than 3 points worse on dataset rows. Every model stays far under 1 billion weights (ours are about 3
million), at most about 30 MB in float16 and 50 ms a stretch on the CPU.

| Step | What | Data | Time on this Mac (estimate) |
| --- | --- | --- | --- |
| T0 | A bigger ISL stranger set, for measuring and fitting bars only: the rest of the in-vocabulary ISL dictionary videos from the net-test candidate list, landmarks extracted, split by seed into tuning and final halves before any tuning (keeping today's 12 and 8 where they are) | ~190 videos, ~100 MB (cap 300 MB), ISLRTC dictionary | under an hour |
| T1 | Basics models: per language, a small head that reads only the basic words above plus one "other" class trained on every other sign, with the camera changes (close framing, lower body unseen, held ends, burst loss) and the signer changes of T3. Head-only on the frozen shipped encoder first, then full fine-tuning; keep the better. In the app it would be a second opinion that orders the options and may propose the guess at its own fitted bar, never sending without a yes. Report basic-word accuracy on strangers and held-out signers, and how often a non-basic sign is called basic | on disk (PopSign, INCLUDE); more PopSign clips of basic words with T6a | head-only minutes; fine-tune 1-3 h |
| T2 | An ASL sentence model built like SignSentencesISL: runs of 2-5 PopSign clips joined without rests, the same camera changes, its own fitted word bar so never-taught runs stay unread; against today's cut-and-read (63% word error on runs) | on disk | 4-8 h |
| T3 | Word models for strangers: SignWordsASL and SignWordsISL retrained with signer changes on top of the camera changes: left-handed mirroring where features aren't mirror-safe, body proportion and hand size jitter, small camera turn and tilt, speed 0.7×-1.4×, whole-hand dropout for a few frames. One run each; a second seed only for a run that looks like it ships | on disk | 6-10 h each |
| T4 | Test-time averaging, no training: the same clip read at a few speeds and both hands' mirror, scores averaged; measure the gain on strangers and the cost in ms | on disk | under an hour |
| T5 | Capacity: wider encoders (384, 512), a third stage, more heads, and finishing the wider ISL model left unfinished (`words-isl-include-cam-lb-w384`); ships only if it beats the 3-million-weight model on strangers' and held-out signers' rows (with data this small it may overfit) | on disk | 4-12 h |
| T6a | PopSign ASL command and greeting words, then more clips per basic sign (CC BY 4.0), feeding T1 and T3 | 50-60 GB fetched, video deleted after landmarks (at most 12 GB on disk at once) | hours of download + extraction |
| T6b | A webcam benchmark of strangers for ASL, measuring only, if its licence allows evaluation (e.g. ASL Citizen's test split) | up to 20 GB | 1-2 h |

Hard examples from the strangers' tuning half would be used for thresholds only, never as training data. Every
download would start with a plan-only pass and its size written down first, under 150 GB in all, the licence read on
the source's own page (only CC BY / CC0 / public domain or similar for training; research-only data for measuring only).
Status file for when it runs: `~/sign-data/access/train-dec2/STATUS.md`.


</details>

## Pick a guess (December 2026)

When Sign to text isn't sure of a line, nothing is sent: the panel asks first (guess and ask, ClickyCore
`SignLanguage/SignGuessAsking.swift`). When one sign alone is in doubt and the reader has two or more plausible
words for it, the question shows them as up to four numbered guesses, likeliest first ("Open …?" then
`1 safari` `2 sarah` `3 sorry`; `SignGuessPicking.swift`). A click, keys 1-4, 1-4 fingers held up, Return or a held thumbs up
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

Four guesses instead of three (2 Dec 2026, the same sets, 0.05 bar): the signed word among the guesses shown went
75.9% → 77.1% of rows on PopSign; strangers (ASL tuning 39.3%, final 42.2%; ISL tuning 50.0%) and INCLUDE (96.8%)
didn't change: a fourth guess that likely is rare.

At a 0.12 bar the row showed on about half as many asked clips (PopSign right among shown, of asked: 28.4%; ASL
strangers 11.4%) with the same share right per row. For never-taught signs every row is wrong, as it should be, and
the person dismisses it; nothing is sent. The stranger and never-taught sets are small (12, 6 and 5 clips), so read
those rows as rough. Asked clips the row doesn't cover keep the yes/no question (one guess, or two unsure signs).

## Ask before sending (December 2026)

Settings › Accessibility › "Ask before sending" (ISL only for now; ClickyCore `SignAskBeforeSending` in
`SignLanguage/SignReading.swift`, saved under `v5.handSigns.signs.askBeforeSending`). Two levels, one default constant:

- **Whenever Vello isn't sure (fewest mistakes)**, the default (Addy's choice, 3 Dec 2026): a word counts as read only
  at 0.98 or more, whatever the model's own bar, and a word inside a run of signs at 0.97. Everything under it becomes
  an unsure sign, so the line is asked about (guess and ask) and nothing goes out without a yes.
- **Less often (a few lines may go out wrong)**: the models' own bars (0.95 from SignWordsISL.reading.json, 0.93 for
  the sentence model), as before.

Fitted on the strangers' tuning halves only, measured with `sign-eval ask` through the app's own reader (3 Dec 2026).
Columns: sent right alone / sent wrong / asked / right in the end, in %; "signer model" is tonight's ISL word model
trained with the person and camera changes (not shipped yet):

| Set | Shipped, less often (0.95 / 0.93) | Shipped, careful (0.98 / 0.97) | Signer model, careful |
| --- | --- | --- | --- |
| ISL strangers, tuning, merged (95) | 8.4 / 8.4 / 82.1 / 41.1 | 3.2 / 0.0 / 95.8 / 44.2 | 2.1 / 0.0 / 95.8 / 44.2 |
| ISL strangers, tuning-2 (83) | 7.2 / 8.4 / 83.1 / 39.8 | 3.6 / 0.0 / 95.2 / 42.2 | 2.4 / 0.0 / 95.2 / 42.2 |
| Held-out signer K | 7.8 / 2.1 / 89.8 / 73.4 | 0.5 / 0.0 / 99.2 / 74.2 | running |
| Held-out signer Q | 29.4 / 1.3 / 68.9 / 86.3 | 5.7 / 0.0 / 94.0 / 87.6 | running |
| INCLUDE test (seen signers) | 76.0 / 0.6 / 23.4 / 97.8 | 36.4 / 0.2 / 63.3 / 97.9 | 31.7 / 0.2 / 68.1 / 97.9 |
| Laptop crop, tight | 45.2 / 0.4 / 40.7 / 80.6 | 16.2 / 0.1 / 69.9 / 80.7 | 14.4 / 0.1 / 71.9 / 81.5 |
| Laptop crop, loose | 50.8 / 0.2 / 41.3 / 86.5 | 21.0 / 0.0 / 71.4 / 86.5 | 18.7 / 0.0 / 73.9 / 86.4 |
| Laptop crop, back | 63.6 / 0.5 / 35.2 / 95.2 | 28.5 / 0.2 / 70.6 / 95.2 | 27.2 / 0.1 / 71.9 / 96.1 |

The careful level sends no wrong line on either stranger half or the two held-out signers, and the signed line is
right in the end as often or more (strangers 41.1 → 44.2%). The cost is questions: Vello asks before most lines (on
familiar signers 63-68% instead of 23%), each answered with one yes. Both bars are needed: the word bar alone still
let 2.1% wrong lines through on strangers. One of the 5 never-taught stranger clips is read as a word at every bar.
ASL keeps one level until its own pair of bars is fitted on its strangers.

**Planned, not built: careful that relaxes per person.** Every yes and no is already kept per person
(SignCorrections, newest 2,000 per language). A sign this person has confirmed several times, with none refused,
could use the quicker bar for them only. It would need: per-sign counts of yes and no for this person (and how often
the first reading was right), a rule fitted on recorded corrections (for example at least 5 yeses and 0 noes in the
last 30 days), and a check that a relaxed sign never goes out wrong more than the quicker level's measured rate. No
such corrections exist yet from real users, so nothing can be fitted tonight.

## Answering without touching the Mac: nod, shake, fingers, thumbs (December 2026)

A question on the hand sign panel can be answered by a nod (yes) or a head shake (no), 1-4 fingers held up (pick that
option of the pick row), a held thumbs up / down, a click, or Return / Escape / keys 1-4. ClickyCore
`SignLanguage/SignQuestionGestures.swift` (`SignHeadGestureReader`, `SignFingerCountReader`, `SignQuestionAnswerRules`)
and `SignAnswerHands.swift` (thumbs); the app's `HandSigns/SignGuessAsker.swift`. The head is read from body points the
camera path already has (nose against the shoulders' middle, in eye distances; no face model). Settings › Accessibility
› "Answer with a nod or a shake" (on).

What may answer what: a nod may say yes to what was signed, to Vello's guess, and to free and countdown steps; never to
a step in the confirm tier or a refused one (send, post, buy, pay, book, delete, discard, merge, deploy, uninstall,
sign out: `SignedLineEndToEndTests.aNodNeverApprovesAStepThatSendsPaysOrDeletes` classifies each such button). Those
keep a thumbs up, a click or a key; the hint says "Thumbs up to send. Shake for no". A shake may refuse anything.

Only a deliberate answer counts (the 2 Dec regression: a hand still signing the next line passed through a thumbs-down
shape and dismissed a question nobody had answered). Every reader ignores the first 0.5 s, needs the shape or
movement to begin after the question shows (a shape already held must be let go first), and takes one answer:

- thumbs: held still 1.5 s (wrist within 0.35 palm), the other hand out of the picture;
- fingers: 1-4 fingers up, thumb in, held still 1.5 s; only while the pick row shows;
- head: still 0.3 s first; then two dips (four swings of at least 0.25 head sizes) within 1.5 s, the other direction
  at most half as much, the shoulders moving at most half as much, every wrist in view within 0.5 head sizes; the
  head track is smoothed over three frames first.

**False answers while people sign normally.** `swift run -c release question-answer-eval --name <set> --manifest
<manifest.csv> --clips <folder> [--split test] [--sample N] [--set name=value]` feeds landmark clips through the three
readers as if a question with a pick row of four were waiting the whole time (each reader starts again after it
answers); nobody in these clips meant to answer, so every answer is false. Tuned on PopSign test, INCLUDE test, FSboard
test and the strangers' tuning halves; INCLUDE val, FSboard val / train sample / Apple and the strangers' final halves
were not looked at while tuning. Counts, as first written → as shipped:

| Set | Minutes | Nods | Shakes | Finger picks | Thumbs up | Thumbs down |
| --- | --- | --- | --- | --- | --- | --- |
| PopSign test (2,000 clips) | 92.9 | 73 → 3 | 0 → 0 | 96 → 0 | 12 → 0 | 0 → 0 |
| INCLUDE test | 35.1 | 30 → 0 | 0 → 0 | 19 → 0 | 0 → 0 | 44 → 3 |
| INCLUDE val | 14.8 | 12 → 0 | 0 → 0 | 9 → 0 | 0 → 0 | 14 → 1 |
| FSboard test | 68.4 | 3 → 0 | 0 → 0 | 265 → 3 | 8 → 1 | 0 → 0 |
| FSboard val | 62.2 | 7 → 0 | 1 → 0 | 209 → 5 | 18 → 0 | 0 → 0 |
| FSboard train sample (1,500 clips) | 170.4 | 23 → 0 | 0 → 0 | 595 → 5 | 42 → 7 | 0 → 0 |
| FSboard Apple | 23.3 | 0 → 0 | 0 → 0 | 83 → 0 | 2 → 0 | 0 → 0 |
| ASL strangers (tuning + final + never-taught) | 12.4 | 5 → 0 | 0 → 0 | 38 → 1 | 5 → 2 | 0 → 0 |
| ISL strangers (tuning + final + never-taught) | 4.3 | 7 → 0 | 0 → 0 | 7 → 0 | 0 → 0 | 1 → 0 |
| All, 484 minutes | 483.8 | 160 → 3 | 1 → 0 | 1,321 → 14 | 87 → 10 | 59 → 4 |
| Per minute | | 0.33 → 0.006 | 0.002 → 0 | 2.73 → 0.029 | 0.18 → 0.021 | 0.12 → 0.008 |

What did it: finger-spelled letters (D, V, W, B) look like counts, so the finger hold went 0.5 → 1.5 s; most false
nods were single frames of body-point jitter on phone video (a shoulder seen a third of a head off for one frame), so
the track is smoothed and a nod needs two dips with the hands quiet; INCLUDE's two-handed signs held thumbs shapes, so a
thumbs answer needs the other hand out of view. These clips are dictionary and game signing, worst case; a real
question appears after a line, when the hands have usually come to rest. Not measured: how often a real nod, shake or
count is caught when meant, on a person at a Mac camera (this Mac has no camera; the clips of ISL dialogues that could
show natural nods are not on disk, and downloads were held). Tests: `SignQuestionGesturesTests`,
`SignGuessAskingTests`, `SignedLineEndToEndTests` (a nod reaches the stand-in brain; a shake sends nothing).

## Basics first (December 2026)

ClickyCore `SignLanguage/SignBasicWords.swift`. The greetings and command words a person signing to Vello needs first,
limited to what the shipped word models have (no retraining):

- ASL (SignWordsASL): hello, hi, good, morning, thank you, yes, no, please, help, open, close, find and look (search),
  push (press), that, up, down, stop, write (type), read, what, where, how, are.
- ISL (SignWordsISL): hello, good, morning, good morning / afternoon / evening / night, how are you, thank you, you,
  letter (mail), computer.
- Gaps, wished for but in neither model: ASL click, mail, this, scroll, back, next, send; ISL yes, no, please, help,
  open, close, search, find, press, click, this, that, scroll, up, down, back, next, stop, send, type, read, what,
  where. They can be taught (taught signs) today, or trained later (below).

When a sign is unsure, a basic word among its guesses is ordered as if 3 times as likely, in the pick row's numbers and
the question's first reading (`SignAskSettings.preferringBasics(of:)`, used by the app's gate). Only the order: how
sure a sign is stays its own probability, so nothing more is sent without a yes, and a never-taught sign is still asked
about or left out (`SignBasicWordsTests.preferringBasicsNeverMakesALineSure`). Measured with `sign-eval ask` (its
basics table; held-out signers):

| Set | Basic option 1 (of asked), off → 2 → 3 → 4 | Basic within the first 4 | Other signs shown a basic word first, off → 3 |
| --- | --- | --- | --- |
| PopSign test, basic words (224 clips, 108 asked) | 49.1% → 53.7% → 55.6% → 58.3% | 74.1% at every setting | - |
| PopSign test sample (500) | - | - | 0.4% → 1.2% |
| INCLUDE test (815; 47 basic, 13 asked) | 92.3% → 92.3% → 100% → 100% | 100% | 1.1% → 1.7% |
| ASL strangers, tuning (115; 6 basic) | 0% at every setting | 0% | 6.1% → 8.5% |
| ISL strangers, tuning (12; 2 basic) | 0% | 0% | 14.3% → 14.3% |
| Never-taught strangers (6 + 5) | - | - | ASL 16.7%, ISL 0%, unchanged |

Sent at once: unchanged at every setting. A lower offer bar for basic guesses (0.06 instead of 0.12) found no basic
word the normal bar missed and only showed more basic words on other signs (ASL strangers 9.6%), so basics use the
normal bar. The strangers' basic-word clips are not among the first 4 options at any setting: the model doesn't read
those people at all, which only retraining (below) can change. Vello's brain is also told what a basic gloss usually
means at a computer ("letter" usually means mail, "push" press, "find" and "look" search, "write" type).

**Basics models, trained (3 Dec 2026, not in the app yet).** A small model per language reads only the basic words
plus one "not basic" class trained on every other sign (`Tools/signs/signs/train_basics.py`; the basic labels are read
from `SignBasicWords.swift`), started from a word model's encoder, head only or fully fine-tuned with the camera and
person changes, seeds' weights averaged (`studio/soup_checkpoints.py`). Measured through `sign-eval` (the app's
reader, `studio/basics_rows.py`), a basic word counted as answered when it is the top class at the bar.

INCLUDE's own test split shares its signers with training, so a model started from the shipped ISL encoder looks far
better there than it is (93.6% of basic clips answered on INCLUDE test, but 5 wrong of 8 answers on the strangers' tuning
half: mouse and screen read as computer, grandmother as you, school and ugly as thank you, all at 0.99 or more). The
honest check is an encoder trained the shipped way without 6 INCLUDE signers and 99 of its words
(`studio/include_signers/make_heldout_split.py`; signers K, Q, W, N to measure, X and C to fit the bar on), with
everything fitted on X and C only. Bar = the lowest with no wrong answer on X and C.

| ISL, new signers K, Q, W, N (38 basic clips with training data, 1,197 other clips) | Bar | Base | Laptop tight / loose | Strangers' tuning half (5 basic of 94) | Never-taught (PopSign read as ISL, 500) |
| --- | --- | --- | --- | --- | --- |
| Word model as the basics reader (same recipe as shipped) | 0.95 (as shipped) | 9 answered, 2 wrong | 3 (1 wrong) / 4 | 1 right, 2 wrong | 0 |
| The same, at a bar with no wrong answer on any row | 0.99 | 0 answered | 0 / 0 | 0 | 0 |
| Basics, head only | 0.95 | 8, 0 wrong | 1 / 1 | 0 | 0 |
| **Basics, fine-tuned, 2 seeds averaged** (2,786,091 weights) | **0.99** | **15, 0 wrong** | 8 (1 wrong) / 9 | 1 right, 0 wrong | 0 |

So for ISL the fine-tuned, averaged basics model answers basic words the word model can only answer with mistakes, and
none wrong on new people at its bar (one wrong on the tightest laptop crop). It is the run without those 6 signers
(`runs/basics-isl-heldout-full-soup`, exported as `SignBasicsISL`, 5.4 MB in float16, 0.9 ms a stretch on the CPU);
it can't read "letter" (no training signer signed it). For ASL (PopSign test signers, Python) the basics models answer
more but are wrong more at the same bar (word model at 0.97: 40.1% of 192 basic clips, 2 wrong of 4,285 others;
basics fine-tuned at 0.99: 50.0%, 10 wrong; head at 0.99: 40.1%, 4 wrong), so ASL keeps reading basics through its
word model. No model reads the ASL strangers' basic clips (0 of 6).

**Test-time averaging (T4), measured and left out.** Reading a stretch at 0.9×, 1× and 1.1× speed and mirrored and
averaging the probabilities (1 ms more a model call on the CPU) moved top-1 by 0 to 0.8 points; at a bar re-fitted on
held-out words (never-taught answered at most 10%) ISL went 78.1 → 77.4-77.9% right overall and ASL 41.1 → 40.7-43.3%
(the best only at the edge of the 10% rule); strangers unchanged. Not worth its cost.

**The one-line guess, worded by Vello's brain** (ClickyCore `Prompt/SignLineGuessPrompt.swift`; the app's
`SignGuessAsker.askTheBrainToWordTheGuess`). When the yes/no question shows (not the pick row), the reader's options per
sign (with how likely each was) go to a small helper-brain turn, which answers `GUESS: <words>`. The line is used only
if every word is one of the signs' guesses, a basic word a guess stands for, or a small joining word, at most 8 words,
and only while nothing has been answered; the answer readers start over when it shows. Otherwise, or after 8 s, the
reader's own guess stays. Settings › Accessibility › "Let Vello word its guess" (on). Tests: `SignLineGuessPromptTests`.

**Real-brain check, outside the app** (`signed-line-brain-check prompts|check <folder>`: the prompts as the app builds
them, each run through `claude -p --tools ""` on the owner's plan, replies parsed and each step's tier classified,
never run; 2 Dec 2026):

| Case | What came back |
| --- | --- |
| Guess: [push 0.31, pocket] + [garage 0.22, that 0.18, sock] (Haiku) | "press garage": push → press, but kept garage over that (used; the local guess was "push garage") |
| Guess: [good, thank you] + [morning, night] | "good morning" |
| Guess: [look 0.30, find 0.26] + [weather, water] | "look weather" (a first run said "search weather") |
| Guess: [down 0.42, sit] | "down" ("scroll" would be refused: nobody signed it) |
| Guess: [hi, hello, hat]; ISL [good morning, good night, morning] | "hi"; "good morning" |
| Line "press this" (Sonnet, the app's main prompt with actions) | no steps: asked to see what the pointer is on (no screen outside the app) |
| Line "good morning" / "hello" | a short greeting, no steps |
| Line "find weather" | a Google search for "weather" (free tier) |
| Line "scroll down" | scroll down 5 (tier refused here, since outside the app there is no target to check) |
| Line ISL "open letter" | first a Spotlight search for "letter"; with the "letter usually means mail" note, opens Mail (free tier) |

So the brain words lines no better than the reader when the reader's top guess is wrong (garage over that), and the
check keeps it from adding anything nobody signed. Needs a person: whether the worded question helps at a camera.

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

Added 3 Dec 2026 (landmarks only, videos deleted after extraction; nothing is redistributed):

- **ISL emergency words** (training, not shipped yet): Adithya V, Rajesh R (Central University of Kerala). 2021. *A
  Video Dataset of the Hand Gestures of Indian Sign Language Words used in Emergency Situations.* Mendeley Data, V1,
  doi:10.17632/2vfdm42337.1. CC BY 4.0. Changed: converted to landmarks.
- **ISLVT** (fetched, not trained on yet): Prachi Waghmare, Ashwini Deshpande. 2024. *Indian Sign Language Video and
  Text dataset for sentences (ISLVT).* Mendeley Data, V1, doi:10.17632/98mzk82wbb.1. CC BY 4.0. Changed: converted to
  landmarks.
- **PopSign ASL v2.1 basic words** (fetched for the next ASL round): as above, CC BY 4.0 as stated on
  signdata.cc.gatech.edu/view/datasets/popsign_v2_1 (3 Dec 2026).
- **ISLRTC ISL dictionary videos** (measuring only, never trained on): Indian Sign Language Research and Training
  Centre's YouTube channel, standard YouTube licence; used as stranger test clips.
