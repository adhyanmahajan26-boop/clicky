> **Hairline (2026-11):** the look is now true black and white with one accent. Tokens: `TheoPalette` in ClickyCore; layout and motion: `Crew/`, `Theme/HairlineIcon.swift`, `Bots/HairlineCards.swift`, `Studio/`. Where this document's older colours or sizes disagree, those win.

# Theo design system (2026-11 redesign)

One sidebar, chat full width, bot settings as a slide-over, one accent.

## Layout
- Window 1280x820 (min 860x560), transparent title bar, title hidden. Sidebar divider runs to the top.
- Sidebar 248, fixed: New bot (Cmd+N), Search (Cmd+K); Home; Pinned; Categories; Bots and Groups sections with collapsible user categories (sentence case, 11 pt text-3); footer Notes, Routines, Connectors, Settings (Cmd+,).
- Rows 32 pt, 8 pt radius, 20 pt avatar tile, name 13/medium, no subtitle; trailing 6 pt dot for working (accent) or unread (text-1).
- Spacing tokens `DS.Space`: 4, 8, 12, 16, 24. Chat measures live in `ChatLayout` (Theme/TheoTokens.swift); no one-off numbers.
- Chat header 56 pt, one for bots, groups and Clicky: avatar 32, name 15/semibold, the CEO chip small, a status pill only while working, needs you or failed (nothing when idle), and one 12 pt status line (the live activity, else Online or Asleep). Model, effort, teams and routines live in bot settings, not here. Right: a small live VM screens button with its count (only while tiles are live), Call as a 30 pt neutral icon button, then ⋯ (Show VM screens, New chat, Settings).
- Bot settings: right slide-over 340 pt over a black 0.18 scrim; never shrinks the chat. Esc closes.
- VM screens: a right slide-over 344 pt over the same scrim, like bot settings; never squeezes the chat. It opens only when asked (the header's live button or ⋯, the sidebar row), never by itself, and is closed at every launch.

## Tokens
Accent (ember): dark #E8704F, light #D9532F — primary button, focus ring, send, selection dot only.
Dark: bg #0E0E10, surface-1 #17171A, surface-2 #1E1E22, hover white 5%, selected white 9%, border white 8%, border-strong white 14%, text #F2F2F4 / #A1A1AA / #6B6B75 / #4A4A52, success #3FB87A, warning #E5A94B, danger #E5594F, info #5B8DEF.
Light: bg #FAFAF9, surface-1 #FFFFFF, surface-2 #F5F5F3, hover black 4%, selected black 7%, border black 10%, border-strong black 16%, text #17171A / #5C5C66 / #8E8E98, success #1F9D63, warning #B7791F, danger #D1453B, info #3B6FD4.
Type: title 22/semibold, headline 15/semibold, body 14 (chat 15, line spacing 1.5), row 13/medium, caption 12, micro 11/medium, code 13 mono, section labels 11/semibold text-3.
Spacing 4 8 12 16 24 32 48. Radii 6 (chips) 8 (rows, buttons) 12 (cards, composer, code) 16 (panels, sheets).
Shadows only on floating UI. No gradients on cards, no emoji in chrome, one accent button per view.

## Bot tiles
Rounded square, radius 28% (continuous), soft two-hue gradient (A → B), 1 px inner stroke white 18%, glyph or 1–2 letter monogram in SF Rounded bold at 46%.
Palette: ember #F2784B→#E0476A, amber #F5B13D→#E8782E, lime #9BD14B→#3FA65C, teal #3FC8B4→#2E8FB8, sky #4EA8F0→#4A6FE0, indigo #6E7BF0→#8A55E0, violet #A468EB→#D152B8, rose #F06A8F→#E24A58, slate #7C8697→#4D5666, graphite #3A3A42→#1E1E24.
Clicky: flat ember tile with the spark-cursor glyph. Theo: graphite tile, white T. Groups: 2x2 mosaic of member tiles.

## Chat
Like an everyday messenger. Column max 720 with a 24 gutter. Chat text 15, line spacing 5 (about 1.5), paragraph gap 14, list gap 6, 20 above a heading, the same while typing and finished. Bot replies: left bubbles, surface-1, radius 16, padding 14x10, hugging the words up to 560 (a code block or table may take the whole 560); lists, code and tables live inside the bubble. Owner: right bubbles in the inverse colour (text-1 fill, background-colour text), no border, at least 80 free on the left. One-to-one chats show no avatar or name on messages; group chats a 20 pt face + name (12 semibold, text-2) above a run's first bubble. 4 between bubbles of a run, 14 between runs (a new author, a card, or a time line). A centred time line (11, text-3: "Today 7:48 AM", "Yesterday 6:02 PM", "Mon 16 Nov 9:15 AM", with the year once it isn't this year) before the first message and wherever more than 15 minutes passed or the day changed (ClickyCore `ChatTimeLine`); a message's exact time is its tooltip. While a bot works with nothing streamed: a small left bubble with three dots and its status word ("Thinking", or the activity); the dots move only while seen and hold still under Reduce Motion. Hover actions (copy) sit beside the bubble, never shifting layout. Cards: one indent (the bubbles' leading edge), max 520, radius 12, padding 16, one border level (rows inside are plain, split by hairlines; a picked radio row is its filled dot and primary text), three text sizes (15 semibold question, 13 body, 12 secondary), at most one filled button and quiet text buttons, the rest under ⋯ (file card: Open + ⋯ with Show in Finder, Save to Desktop/Downloads, Copy Path; run result: its primary action + ⋯). The brief card keeps its cover at 520. Composer: one row, radius 20, hairline border (text-2 strength on focus, accent while dictating): + (Attach file, Mention a bot; typing @ still works), the field ("Message <name>", "/ for commands" shown quietly at its end once focused and empty), model chip, mic, send (30 pt accent circle; stop while generating). Code blocks surface-2 with a 28 pt header strip.

## Motion
At rest nothing runs. A resting bot blinks and glances on a sparse schedule (a handful of redraws every few seconds); sidebar icons move on hover or when open; arrows run on hover. Working bots animate fully. Reduce Motion stills all of it.
Hovers .snappy(0.18); panels spring(0.35, 0.86) with 24 pt slide + fade; message arrival fade + 6 pt rise 0.2 s; streaming text appended without per-character animation; respect Reduce Motion.
