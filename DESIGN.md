---
version: alpha
name: PRHub
description: >-
  The design reference for PRKit and PRHub. These tokens are the only source of the screens' colours, type, spacing,
  corners, motion and icon style: `make -C app design` writes the colour sets and PRKitDesign's DesignTokens.swift
  from them. Agent Pager, which embeds PRKit, takes its type, spacing, corners and motion from here.
colors:
  # The accent: controls only (buttons, tab selection, More), never a row's content.
  primary: "#F15D34"
  # Text and quiet text (meta, what you did, the ticket line).
  ink: "#000000"
  ink-dark: "#FFFFFF"
  ink-quiet: "#3C3C4399"
  ink-quiet-dark: "#EBEBF599"
  # The page, a block on it, a field or quiet button, and a hairline.
  ground-page: "#F2F2F7"
  ground-page-dark: "#000000"
  ground-card: "#FFFFFF"
  ground-card-dark: "#1C1C1E"
  ground-fill: "#7676801F"
  ground-fill-dark: "#7676803D"
  line: "#3C3C434A"
  line-dark: "#54545899"
  # The page under the Mac's PR list, where each PR is a card. The Mac's window and a block on it are one colour
  # (#1E1E1E in dark, white in light), so the list's page is its own: a step darker in dark, the phone's page in light.
  ground-list-mac: "#F2F2F7"
  ground-list-mac-dark: "#141414"
  # States: GitHub's, light and dark.
  tone-good: "#1A7F37"
  tone-good-dark: "#3FB950"
  tone-bad: "#CF222E"
  tone-bad-dark: "#F85149"
  tone-waiting: "#9A6700"
  tone-waiting-dark: "#D29922"
  tone-merged: "#8250DF"
  tone-merged-dark: "#A371F7"
  # Words on the accent or a tone. Black in dark: white on a dark tone (#3FB950) is 2.5:1, black is 8:1.
  on-accent: "#FFFFFF"
  on-accent-dark: "#000000"
  # Words on the person's own chat bubble: white in dark too. Jai's call over on-accent's contrast rule.
  on-bubble: "#FFFFFF"
  # Linear's mark, and nothing else.
  linear: "#5E6AD2"
typography:
  # One family for every style: change `system` here (any installed font's name) and every style follows.
  large-title: { fontFamily: &family system, fontSize: 34px, fontWeight: 400 }
  title: { fontFamily: *family, fontSize: 28px, fontWeight: 400 }
  title2: { fontFamily: *family, fontSize: 22px, fontWeight: 400 }
  title3: { fontFamily: *family, fontSize: 20px, fontWeight: 400 }
  headline: { fontFamily: *family, fontSize: 17px, fontWeight: 600 }
  subheadline: { fontFamily: *family, fontSize: 15px, fontWeight: 400 }
  body: { fontFamily: *family, fontSize: 17px, fontWeight: 400 }
  callout: { fontFamily: *family, fontSize: 16px, fontWeight: 400 }
  footnote: { fontFamily: *family, fontSize: 13px, fontWeight: 400 }
  caption: { fontFamily: *family, fontSize: 12px, fontWeight: 400 }
  caption2: { fontFamily: *family, fontSize: 11px, fontWeight: 400 }
  code: { fontFamily: system-mono, fontSize: 12px, fontWeight: 400 }
# The Mac's size for each style, at View → Actual Size (MacTextSize 1.0): the Mac has no Dynamic Type, and the
# iPhone's sizes read a size too big there. Apple's macOS sizes, with nothing under 11 pt, so secondary lines stay
# readable. Same family and weights as typography.
x-mac-typography:
  large-title: 28px
  title: 22px
  title2: 18px
  title3: 16px
  headline: 14px
  subheadline: 13px
  body: 14px
  callout: 13px
  footnote: 12px
  caption: 11px
  caption2: 11px
  code: 12px
rounded:
  # Inside a block (buttons, fields, nested issue pills), a card of its own, and a chat bubble or the chat field.
  sm: 10px
  md: 14px
  lg: 18px
spacing:
  xxs: 2px
  xs: 4px
  sm: 8px
  md: 12px
  lg: 16px
  xl: 24px
components:
  page: { backgroundColor: "{colors.ground-page}" }
  block: { backgroundColor: "{colors.ground-card}" }
  row-title: { textColor: "{colors.ink}", typography: "{typography.subheadline}" }
  meta: { textColor: "{colors.ink-quiet}", typography: "{typography.caption}" }
  chip: { typography: "{typography.caption2}", rounded: "{rounded.sm}", backgroundColor: "{colors.ground-fill}" }
  button: { textColor: "{colors.primary}", rounded: "{rounded.sm}" }
  box: { rounded: "{rounded.md}", backgroundColor: "{colors.ground-card}" }
  separator: { backgroundColor: "{colors.line}" }
  diff: { typography: "{typography.code}" }
  state-good: { textColor: "{colors.tone-good}" }
  state-bad: { textColor: "{colors.tone-bad}" }
  state-waiting: { textColor: "{colors.tone-waiting}" }
  state-merged: { textColor: "{colors.tone-merged}" }
# How long things take to move: AppMotion's fold (opening, closing, arriving), swap (one state replacing another in
# place), press (a control's press and focus) and screen (a Mac screen pushed or returned to).
x-motion:
  fold: 280ms
  swap: 180ms
  press: 120ms
  screen: 300ms
# Every SF Symbol's variant (none, fill, circle, circle-fill, square, square-fill), set once at the app's root. Which
# symbol means what is AppIcon.swift.
x-icons:
  variant: none
---

# Design

This page is the design reference for PRKit and PRHub. The tokens above set PRHub's type, colour, spacing, corners and
motion; the shared parts below set how each thing looks. Agent Pager embeds PRKit and follows this page for everything
PRKit draws.

**The rule:** new UI is built from these tokens and parts. A view never types a font size, colour, padding, gap,
corner or animation. SwiftLint's `design_*` rules fail `make lint` and CI when one does (see Checking).

**How an agent uses this:** find the object's part in Components and put each element in its named place. If no part
fits, extend the nearest one rather than writing a near-copy. If that isn't possible, stop and ask.

Sections follow Google's `DESIGN.md` order. The contracts in Components use the shape of Design System Contracts and
Adobe Spectrum's component format: named parts, placement, states, rules and anti-patterns.

## Making a change

PRHub is a consumer app: a look should change in one place and stay consistent everywhere. Edit the one line below,
run `make -C app design` if it is a token, then look at the screenshots (Checking).

| To change | Edit | Reaches |
|---|---|---|
| The font family | `fontFamily` in `large-title` above | every text style |
| A text size | that style's `fontSize` above (`footnote: 13px`) | every view using `.appFootnote` |
| A text size on the Mac | that style in `x-mac-typography` above (`footnote: 12px`) | every view using `.appFootnote` on the Mac |
| Which size a part uses | the part's view (PRSectionTitle, PageHeader, PRButtonStyle) | every place the part is used |
| The accent | `colors.primary` | buttons, tab selection, focus rings, your own chat bubbles |
| A state's colour | `tone-good`, `tone-bad`, `tone-waiting`, `tone-merged` (and `-dark`) | state icons, signals, chips, review words |
| The page or block colour | `Color.groundPage`, `Color.groundCard` in `PRKitDesign/AppColor.swift` | every page and block |
| The page under the Mac's PR cards | `colors.ground-list-mac` and `-dark` above | `Color.groundList` on the Mac |
| A spacing step | `spacing` above (`md: 12px`) | every gap and inset on that step |
| A corner | `rounded` above: `sm` buttons and fields, `md` boxes, `lg` chat | every button, field, box or bubble |
| A part's own measure | `PRKitDesign/Metrics.swift` (`PRStyle`, `ChipStyle`); a chat's, jai/agentchatkit `ChatStyle.swift` (`ChatStyle`, `MarkdownStyle`) | that part everywhere |
| How fast things move | `x-motion` above | every `AppMotion` animation |
| The icon style | `x-icons.variant` above | every SF Symbol |
| A meaning's icon | `PRKitDesign/AppIcon.swift` | every place showing that meaning |

PRKitDesign is public: a change there reaches Agent Pager at its next PRKit tag. A new or removed public name needs a
new minor version tag (AGENTS.md, Releases).

## Feature map

Every feature, where it lives, and what draws it. Before changing how something looks, find every row that shows it:
all of them are in scope. A new screen adds a row here and a step in `PRHubScreenshotTests`.

| Feature | Where | Drawn by |
|---|---|---|
| Sign in with GitHub | first run, on the hosted Worker | `OnboardingView`, `SignInWithGitHubButton`, `PageHeader`, `PRPageBlock` |
| Sign in again | GitHub signed the person out | `SignedOutView`, `PageHeader`, `PRPageBlock` |
| Connect to a pr-worker | first run, when the build allows it (`PRHUB_SELF_HOSTED`), under "Connect your own Worker" | `OnboardingView`, `SetupCodeScanner` |
| Sample PRs | onboarding's "Try with sample PRs" | the PR screens over `PRSampleSet.prHub` |
| PR list | PRs (For review, My PRs, and Active reviews for open unapproved PRs with an Ask AI chat) | `PRsView`, `PRsList`, `PrListBlock`, `PRSectionTitle`, `PRSwipeRow`, `PRAskLine`; on the Mac each row is a `PRRowCard` |
| Review shortcut | PRs → a row's Review button, its swipe right, or its long-press menu | `PrListBlock`, `PRSwipeRow`, `PullRequestOpener` |
| PR filter | PRs → Filter | `PRFilterPanel`, `PRSectionTitle` |
| PR description | PRs → a PR: its title, who it is from, its tickets, then the way into its diff and the review buttons, the PR at a glance, status, description and conversation | `PRScreen`, `PRDescriptionView`, `ObjectReferenceLines`, `PRChangesCard`, `PRReviewActions`, `PRKeyLinesSummaryCard`, `PRStatusCard`, `.prCard()`, `PRCommentText`, `PRThreadCard` |
| PR labels | PRs → a PR → circular outlined ellipsis button (`...`) opens the repo's labels in a dropdown popover with checkboxes and colour dots; labels matching Settings → Quick labels render directly as one-tap checkboxes on the PR | `PRHeaderLabels`, `PRLabelMenuButton`, `PRQuickLabelToggle`, `PRLabelsPanel`, `QuickLabelsSection`, `StatusChip` |
| Ticket warning labels | Settings → Ticket warning labels: contains or exact label rules (empty by default, plus one-tap chips from seen ticket labels) that flag matching Linear tickets with a red warning chip wherever the ticket appears | `TicketWarningLabelsSection`, `PRTicketWarningLabels`, `TicketLine`, `StatusChip` |
| Review in the background | PRs → a PR → Approve, Request changes or Comment → send: the box closes, the toast follows the review | `PRReviewComposer`, `PRReviewToastView` |
| Ask AI | PRs → a PR → the toolbar, a line's comment box, or a key line's Explain; composer bar pairs `ModelReasoningChip` with a persisted `Auto-approve` toggle (`PRAskAutoApproveChip`) that executes GitHub & Linear actions directly without confirmation cards; on macOS, Pop out opens a standalone resizable window sharing the live chat | `PRAskSheet`, `PRAskWindowView`, `PRAskConversation`, `PRAskAutoApproveChip`, `SessionComposer`, `PRHubMacAsk` |
| Ask AI at work | a chat going on, or answered, after its sheet closed: the PR's Ask AI tinted (a badge once answered), a bar above the tabs on that PR's pages, a line on its row in the list; any number of PRs at once | `PRAskToolbarButton`, `PRAskStatusBar`, `PRAskLine`, `PRAskActivity` |
| PR diff | PRs → a PR → Review changes, or Files changed | `PRDiffScreen`, `DiffTableView`, `PRDiffPage`, `PRNavigator`, `PRReviewActions` |
| Settings | Settings; signed in: account, GitHub access, Anthropic key, Sign out, Delete account | `PRHubSettingsView`, `PRPageBlock`, `PRValueLine`, `AnthropicKeySection`, `DeleteAccountSheet` |
| GitHub access | Settings, signed in: each account the PRHub App is installed on (its repositories, Suspended), each opening its settings on GitHub, then Add another account; read again on every foreground | `GitHubAccessBlock`, `GitHubInstallationLine`, `PRAvatar`, `StatusChip` |
| Diff display | Settings → Diff display, and the diff toolbar's `Aa` popover: wrapping (Wrap vs Scroll), line numbers (Compact, Both, Off), font size (9 to 20 pt, with Compact/Default/Large presets) and face | `DiffDisplayButton`, `DiffFontSection`, `PRPageBlock`, `DiffFont`, `DiffLineNumbers` |
| No PRs yet | PRs, hosted, nothing listed: where the App is installed, and where it is missing or suspended | `PREmptyHint` in `PRsView` |
| iPad | the phone's tabs, every orientation; a regular width puts the list beside the PR | `PRsSplitView`, `PRDiffShortcuts`; `readableContentWidth()` centres scroll views |

## Overview

Principles, in order:

1. **A departures board.** One line per thing, the status always in the same place, so the eye learns where to look
   once. A row is finished when you can answer "what is it, where does it stand, what do I do" without reading all
   of it.
2. **Tight corners, roomy text, small type.** Corners are 6 and 8 pt; words sit 12 pt from a box's edge; text is
   footnote and caption, not body.
3. **Never stock.** iOS's defaults are where a screen starts, not where it ends: no `.bordered` capsules, no rounded
   text fields, no body-size text in a list.
4. **One part per thing.** A thing looks the same wherever it appears, because one view draws it.
5. **It moves.** Anything that opens, closes or arrives animates. A screen that jumps is unfinished.
6. **In place first.** Things open where the eye already is.

Hierarchy, most important first. Words get their weight from type; states from colour and shape.

1. **What is it:** the title. The only semibold line in a row.
2. **What do I do:** the note, and an "Asked again".
3. **Where does it stand:** state, then signals.
4. **Where and how old:** the meta line.
5. **What supports it:** the ticket. Weaker than every part of the PR.

The PR leads. A ticket leads only when an item has no PR. The app never says one thing twice: a title's `[NM-704]` goes
when the block shows NM-704.

## Colors

Every colour is a role in `PRKitDesign/AppColor.swift`. Views use the role, never a colour.

| Role | Use | Allowed on |
|---|---|---|
| Text | `Color.ink` (or `.primary`) | titles, notes |
| Quiet text | `Color.inkQuiet` (or `.secondary`) | meta, counts, section titles, what you did, the ticket line |
| Tones | `Color.toneGood`, `.toneBad`, `.toneWaiting`, `.toneMerged`: GitHub's, light and dark | a state, a signal, a review's word, a problem |
| On a colour | `Color.onAccent`: white in light, black in dark | words and spinners on the accent or a tone, except a chat bubble |
| On a bubble | `Color.onBubble`: white in light and dark | words on the person's own chat bubble |
| Accent | `.tint`, `Color.accentColor` | controls only: buttons, tab selection, a focused field's ring, the open PR's card edge, a key line's marks in the diff (`DiffStyle.keyLineMark`). Never a row's content |
| Ground | `Color.groundPage`, `Color.groundCard` | the page, and a block or box on it. Both, always: `.background` is black on black in dark |
| List ground | `Color.groundList` | the page under a list of cards: the Mac's PR list (PR card). Off the Mac it is `groundPage` |
| Hover | `Color.groundHover` | over a card's ground under the pointer, and under the open PR's card |
| Fill | `Color.groundFill` | behind a field or a quiet button |
| Line | `Color.line` | a box's hairline border |
| Scrim | `Color.scrim` | the dim under a side panel |
| Linear | `LinearMark`; a state's own colour from Linear's API | the mark and circle only, never words |

Tones are the colour sets DESIGN.md writes. Text, grounds, fill, hover and line are the system's, so they follow
Increase Contrast and lift a step inside a sheet; their tokens above hold the same values. The Mac's list ground is
the one ground that is DESIGN.md's own value: the system has none darker than its window. PRKitDesign draws it from
`ColorTokens`, which `make -C app design` writes, so an app that embeds PRKit needs no colour set for it. A tone means
the same everywhere:
approved and passing are good, changes requested and failing are bad, pending and outdated are waiting. A review that
only commented is quiet, not a tone. `.tertiary` is not for words: it fails contrast. Nothing is told apart by colour
alone.

## Typography

Every style is `AppFont`: `.appTitle3`, `.appSubheadline`, `.appFootnote`, `.appCaption`, `.appCaption2`, or
`.app(_:design:weight:)`. Never `.body`, `.caption` or `.system(size:)`. Regular or semibold. One family, from the
tokens. Each style follows Dynamic Type.

The scale, at the default text size: caption2 11, caption 12, footnote 13, subheadline 15, callout 16, body 17,
title3 20.

**The Mac** has its own size for each style (`x-mac-typography`): caption2 11, caption 11, footnote 12, subheadline 13,
callout 13, body 14, title3 16, code 12. View → Make Text Bigger and Make Text Smaller scale all of them together
(`MacTextSize`); Actual Size is these sizes. What is sized with the text (an avatar, a mark, a row's padding) scales by
`MacTextSize.layoutScale`, the Mac's body over the iPhone's times the chosen scale, so it keeps its size beside the text.

| Style | Weight | Used for |
|---|---|---|
| `.appTitle3` | semibold | a screen's or a sheet's title (`PageHeader`) |
| `.appSubheadline` | semibold | an object's title (a PR row's title), and a heading over a page's comments |
| `.appFootnote` | semibold | a section's title (`PRSectionTitle`), a comment's author, buttons (`PRButtonStyle`) |
| `.appFootnote` | regular | notes, summaries, Ask AI messages (`PRAskConversation`), and all that people write on a PR (`PRCommentText`) |
| `.appCaption` | regular | meta, signals, what you did, the ticket line, a check's name |
| `.appCaption2` | semibold | inside a chip (`StatusChip`) |
| `.app(.caption, design: .monospaced)` | regular | a file and line reference outside the diff |

**A heading is a step bigger.** A section's heading is one step bigger than the content under it, and it follows the
content's size: when the content grows or shrinks, the heading moves with it. "Conversation" (subheadline) over comments
(footnote) is one; the diff's file header is the other: `DiffFont`'s face, bold, 2 pt over the code, at any diff font
and text size. Its chevron is the same size folded or open, and its viewed mark is about the path's size and grows with
it, in a tap target of 44 pt at least, the header row's height, that never
moves the path or the counts. A path too long for its row shrinks first, down to the code's size and no smaller, then
scrolls sideways in its room, opening at its end with a soft fade on any scrolled edge so the file's name is what shows
and the folders are a swipe away; the whole path is also in the Files panel.

**Long lines wrap.** A line too long for the diff wraps in the diff's width, so every line is read to its end by
scrolling down and nothing scrolls sideways: a sideways scroll of a tall diff fights the scroll down and the back swipe.
It breaks at a word's end where the line has words (prose in a README, a comment, a string, code), and wherever the
row ends where it has hardly a space, fewer than one in sixteen characters (minified code and data), so those rows are
full. Leading indentation on wrapped code lines is applied via paragraph indentation (at most a third of the room on the
first row and a quarter on continuation rows) so deeply indented tokens never wrap onto a blank first line below their
line number and `+`/`-` marker. The line's numbers and sign stay beside its first row.
A tab is four columns. A line that opens cut, a minified file's one line, is drawn a kilobyte a row
(`DiffDocument.pieceBytes`), each piece ending after a space, a comma or a semicolon where it can: no megabyte is laid
out at once. A minified line of more than a kilobyte, and any line of more than four (`DiffDocument.wholeBytes`),
opens cut: its first twenty rows (`DiffWrap.shownRows`; fewer on a wide screen, where its first kilobyte ends sooner),
then **Show full line** with the line's size, in the accent. A file saved as one line is changed as two, the old and the
new, and twenty rows each with their buttons are one phone screen, so the next file is a swipe away. The button opens
the whole line for as long as the PR is open, and **Show less**, under its end, cuts it again. A paragraph written as one
line is read whole, with no button. **Wrap lines**, under the
panel's list of files beside Changed lines only, turns wrapping off for the device: each line is then one row, cut with
`⋯` past 160 columns, and the code scrolls sideways as one sheet.

**Hidden lines.** GitHub's diff shows three unchanged lines round each change. Where a file has more, over its first
hunk, between two hunks or after its last, a row on the hunk header's ground offers them, in the accent like Show full
line: **Show 12 hidden lines**, or **Show hidden lines** after the last hunk, where only the file's text says how many.
A press reads the file's text at the PR's head, once for the PR and kept on the device, and the row gives way to its
lines: unchanged lines with their numbers in both files, wrapped and cut as any line is. While the file is read the
row keeps its words and turns the small spinner after them. **Show less**, under the lines, closes the gap again. A
gap of more than 2,000 lines (`DiffRows.gapLimit`) opens as its first and last 200 (`gapEdge`) round **Show N more
lines**. A read that failed says why in the row's place, as a pending comment's refusal does (`appFootnote`,
`toneBad`, then Try again in `PRButtonStyle(.secondary)`): "This file is too large to show." over 1 MB, "This file is
binary.". A file's header has a menu, a long press on iPhone and iPad and a right click on the Mac, with one item,
**Show whole file**: it opens every gap of the file, is ticked while on, reads the same on and off, and is how a file
renamed with nothing changed is read. A new, a deleted or a binary file has no rows and no menu: its diff is all there
is. Changed lines only leaves hidden lines and their rows out. GitHub takes no comment on a line outside the diff's
hunks, so the box of such a line says "This line isn't in the diff, so the comment goes on the file." (`appFootnote`,
secondary) and keeps the comment as a pending comment on the file, its words starting "Line 12: "; with a Worker that
has no pending reviews the line takes no comment.

**The diff stops at its sideways edges.** With Wrap lines off, the code stops at its left and right edges, with no
bounce, so the file header and the threads and notes, which stay where the screen is, are never pulled off it.

**Diff line numbers.** Configurable via `DiffLineNumbers` (the diff toolbar's `Aa` popover and Settings → Diff display):
**Compact** (default on iOS: one tight right-aligned column showing the new line number, or the old one on deletions),
**Both** (default on macOS: old and new columns side by side), or **Off** (hidden for maximum code width). A dedicated
single-column `+`/`-` gutter marker separates the line numbers from the code. With Wrap lines off, line numbers scroll
sideways with their code.

**The diff font.** Code (a diff, a code block, a line quoted in the comment box) is `DiffFont`: one monospaced face and
a size, chosen in Settings → Diff font and kept on the device. The default is the `code` token, the system's monospaced
font at 12 pt. The size follows Dynamic Type. The faces other than the system's ship in PRKit with their OFL licences.

## Layout

### Spacing

Space is 2, 4, 8, 12, 16 or 24 pt, `Space.xxs` to `Space.xl`: 2 for an optical nudge, 4 inside a group, 8 between
groups and between blocks, 12 for the avatar's gutter and a box's inset, 16 for page insets and the ticket's step in,
24 above a section. A gap that is none of these belongs to one part, and lives in `Metrics.swift` with a name.

Three columns, the same on every row: **leading** (avatar or `LeadingIcon`, `RowGrid.leading` 32 pt, grows with the
text; an icon is centred in it, so a wide icon never moves the title), **text**, and **state** (24 pt, right edge).
Text stays at the avatar's width plus 12, so a part that sits at the text column follows the avatar when the text
grows.

Division follows these boundaries. Keep edges quiet and continuous.

| Between | Signal |
|---|---|
| Sections | the section's title, on the page's grey |
| Blocks | a band of the page's grey, 8 pt, across the whole width |
| PRs in the Mac's list | a card each, 8 pt apart on the list's ground (PR card): the Mac's page and block are one colour, so a band of the page can't be seen there |
| Sidebar and detail | the system's `Divider`, extending through the safe areas; the system owns its thickness and contrast |
| A PR and its tickets | the rail: a line from the first avatar, turning right to each ticket |

Rows and blocks go to the screen's edges; their corners are square. The Mac's PR list is the one exception: its
rows are cards (PR card). A list with notes scrolls in a plain `VStack`: a
note's block measures its own height, and a `LazyVStack` rebuilds it from nothing and never settles. The PRs tab has no
notes, and is lazy.

### Corners

`Radius.sm` 6 for anything inside a block: a button, a field, a code block. `Radius.md` 8 for a box of its own
(`.prCard()`, a PR's card in the Mac's list). `Radius.lg` 18 for a chat bubble and the chat field. Corners are continuous. A chip and a state icon's
ring are capsules and circles.

### Navigation

A PR and its diff are two screens on one stack, as on GitHub. `PRRoute` names them; `PRNavigation` holds them.

- **PR → diff is a push.** The PR's `PRChangesCard` (Files changed · N, with the lines added and removed, and Review
  changes) pushes the diff. Review changes opens its panel on Key lines, as the Review shortcut does, unless a
  line's comment box is open there; Files changed leaves the panel to its button. Back from the diff is the PR, and Back from the PR is where it came from. No
  segmented control switches them.
- **The Review shortcut.** A PR row's Review button (in the state column, under the state), its swipe right and its
  long-press menu push the PR with its diff on top, the panel open on Key lines. Back goes diff → PR → list, never
  skipping one. The menu also has Open, Open in GitHub and Copy link, and whatever the row's swipe holds.
- **Links land where they point.** A link to a PR opens the PR; a link to its files (`…/pull/N/files` or `/changes`)
  opens the diff with the PR under it.
- **Wide screens.** By size class, never by device. A regular width (an iPad, full screen or a wide Split View) puts the
  list in a column and the picked PR beside it; what the PR opens stacks over it there. A diff takes the list's room,
  and its panel is a column beside the code when there is room for both (`PRPanelPlacement`). A compact width (a phone,
  Slide Over, a narrow Split View) is the phone's stack. A change of width keeps what is open.
- **The top bar is solid.** A PR's page scrolls up to its bar's foot and no further: the bar is the page's own ground
  (`titleClearOfThePage()`), as the diff's bars are, so no words are read behind the title. The system's soft edge left
  them readable under an iPad's title, which sits below the tabs.
- **The keyboard.** On the diff: ⌥⌘↓ and ⌥⌘↑ the next and previous file, ⌃⌘V Viewed on the file at the top, ⌥⌘0 the
  panel (`PRDiffShortcuts`).

### Tappable objects

Interactive affordance follows three distinct tiers so a person can tell static metadata from navigable objects and
controls without trying them first (Apple HIG, Clarity):

| Tier | Examples | Surface | Text weight & ink | Trailing cue | Feedback |
|---|---|---|---|---|---|
| Static metadata | PR ref & opened age, branch line, meta line, counts | none (sits on page or block ground) | `Color.inkQuiet`, regular | none | none |
| Tappable object | Linear ticket (`TicketLine`), Files changed (`PRChangesCard`), GitHub installation (`GitHubInstallationLine`), external check (`PRCheckLines`) | standalone on a page: `Color.groundCard`, `Radius.md`, `Color.line` hairline (shifts to `toneBad` hairline when flagged); nested inside a block/rail: rail-integrated, no double border | identifier in `Color.ink` (medium on compact lines, semibold on full rows); supporting text stays `Color.inkQuiet`; never louder than the PR title | honest destination glyph when tappable: `AppIcon.drillIn` (`chevron.right`) for in-app push, `AppIcon.openExternally` (`arrow.up.right`) for external/browser-sheet links; omitted when non-tappable | hover: `Color.groundHover` (`AppMotion.press`); press: `Color.groundFill` + `PRStyle.pressedOpacity` |
| Control | `PRButtonStyle`, `PRQuickLabelToggle`, `PRLabelMenuButton` | `Color.accentColor`, `Color.groundFill`, or outlined stroke in `Radius.sm` / circle | `appFootnote` semibold or `appCaption` medium | none (icon leads) | press: `PRStyle.pressedOpacity` |

Accent orange stays reserved for controls and active selection, never for entity links. Nothing looks tappable unless
tapping it actually opens something.

## Components

The shared parts. Use these; extend one rather than writing a near-copy. Each is the only place its thing is drawn.

| Part | What it draws | Where it lives |
|---|---|---|
| `PrListBlock`, `PullRequestRow`, `TicketRow` | an item in a list: its PRs, note and ticket | PRKit `Lists/` |
| `PullRequestLine`, `TicketLine` | a PR or ticket on one line, under something else | PRKit `Lists/ObjectLines.swift` |
| `ObjectReferenceLines`, `ObjectReferenceLine` | the PRs or tickets something names, a line each, each opening its page: a PR's tickets, Agent Pager's thread accessory | PRKit `Lists/ObjectLines.swift` |
| `PRRowCard`, `.prListRow(isSelected:)` | a row of the PRs list as its platform sets it apart: a card on the Mac, the block across the width on the phone and the iPad | PRKit `Lists/PRRowCard.swift` |
| `PrStateIcon`, `PrStatusMarks`, `PrJaiMarkLabel` | a PR's state, its signals, what you did | PRKit `Lists/PrListParts.swift` |
| `PRSectionTitle` | a section's title on the page's grey | PRKit `Parts/` |
| `.prCard()` | a box on a PR's page | PRKit `PRParts.swift` |
| `PRAuthorLine`, `PRAvatar` | who said it and when | PRKit `PRParts.swift` |
| `PRCommentText`, `MarkdownText` | what people and agents write, in GitHub's Markdown: one renderer for descriptions, comments and chat | AgentChatKit `MarkdownText.swift` (`PRCommentText`: PRKit) |
| `PRButtonStyle` | every button on a row or screen, its icon and words included | PRKit `PRParts.swift` |
| `PRReviewActions`, `PRReviewBar`, `PRReviewComposer` | a review: Approve, Request changes and Comment as one bar, and the box each opens, on a PR's page and under its diff | PRKit `PRReviewActions.swift` |
| `PRAskStatusBar`, `PRAskLine` | a PR's Ask AI chat at work or answered while its sheet is away: the bar in the tab bar's bottom accessory on that PR's pages, and the line on its row's rail; each a spinner and the agent's words, or a green tick and Answer ready | PRKit `PRAskActivity.swift` |
| `PRReviewToastView` | a review on its way after its box closed: Submitting, then what landed, or why it didn't with Retry | PRKit `PRReviewToast.swift` |
| `.prField(isFocused:)` | every field you type in | PRKit `PRParts.swift` |
| `InlineComposer` | writing on a PR, in place | PRKit `PRParts.swift` |
| `StatusChip` | state words outside lists | PRKit `Parts/` |
| `SessionBubble`, `SessionComposer` | a message in a chat, and its field; with `ComposerAttachments`, screenshots on it (a paperclip whose menu offers Photos, Files and, while the clipboard holds a picture, Paste; a tray of thumbnails above the field, no room taken while empty) | AgentChatKit |
| `ChatView`, `ChatMessage` | the one chat screen: messages, ticks, tool lines, keeping the reader at the end, the field at the foot, and "Wait, what?" under the agent's newest words where the host turns it on (`waitWhat`; off in Ask AI and Feedback); a host's extras in its slots. Agent Pager's threads, Ask AI and Feedback are each one. A long press on a bubble is Copy, the whole message | AgentChatKit `ChatView.swift` |
| `DeliveryTicksLine`, `.followsChatEnd` | under one of Jai's messages, how far it got (one drawn tick: the Worker has it; two, the second 5 pt along and tucked behind the first: the agent has it); a chat that keeps its reader at its end as an answer grows it. Agent Pager's threads and Ask AI draw with the same ones | AgentChatKit |
| `IconText`, `.labelStyle(.iconText)` | an icon and its words | PRKitDesign |
| `sidePanel` | a panel from the right | PRKit `Parts/SidePanel.swift` |
| `PRSwipeRow`, `PRSwipeAction` | the one swipe on a row: right for Review changes, left for Remove me | PRKit `Phone/`, `Parts/` |
| `PRChangesCard` | a PR's way into its diff: Files changed and Review changes | PRKit |
| `PRPageBlock`, `PRBlockNote`, `PRValueLine` | a page of blocks (onboarding, Sign in again, Settings): a block, the note under it, a setting's name and value | PRKit `Parts/PRPageBlock.swift` |
| `GitHubAccessBlock`, `GitHubInstallationLine` | where a GitHub App is installed: one line per account, opening its settings on GitHub | PRKit `Parts/GitHubAccessBlock.swift` |
| `PageHeader`, `ProblemLine` | PRHub's own pages: a title, why something failed | app `Views/PageParts.swift` |

### Status

Three kinds, one look each.

| Kind | What | Looks like | Where |
|---|---|---|---|
| State | where the object stands. Exactly one | PR: `PrStateIcon`. Ticket: `LinearStateCircle` | state column |
| Signal | a fact about a PR | `PrStatusMarks` | under the meta line |
| What you did | your review, or that you opened it | grey words; "Asked again" `toneWaiting`; "You're blocking" `toneBad`; "You approved" `toneGood` | last line |

A PR's state is GitHub's own, never worked out. First match wins:

| Data | State | Symbol | Tone |
|---|---|---|---|
| `found` is null | Resolving… | clock | quiet |
| `found` is false | Not found | question mark | `toneWaiting` |
| merged | Merged | GitHub's merged | `toneMerged` |
| closed | Closed | GitHub's closed | `toneBad` |
| draft | Draft | GitHub's draft | quiet |
| open | Open | GitHub's open | `toneGood` |
| anything else | Resolving… | clock | quiet |

Every icon comes from `AppIcon`, by meaning. A review is always a person: approved `person.fill.checkmark`, changes
requested `person.fill.xmark`, needs review `person.fill.questionmark`. A check is never a person: passing is a dot,
failing an x, running a clock. No two meanings share a symbol.

Signals are `signalMarks`: checks, review, merge, in that order. Merged and closed PRs have none. A draft's only merge
signal is Conflicts. No pills in a list: `StatusChip` is for elsewhere.

### PR row

```text
name: PullRequestRow
purpose: One PR in a list. The whole row is one tap target and opens the PR.
parts:
  avatar:  { row: 1, column: leading, holds: "author's GitHub picture; nothing, never an empty circle, with no author" }
  title:   { row: 1, column: text, holds: PR title else the item's title else the ref, font: appSubheadline semibold, lines: 3 }
  state:   { row: 1, column: state, holds: PrStateIcon, centred on the title's first line }
  meta:    { row: 2, column: text, holds: "first name · repo#N · age", font: appCaption, lines: 1 }
  signals: { row: 3, column: text, holds: signalMarks, optional: true }
  yours:   { row: 4, column: text, holds: PrJaiMarkLabel, optional: true }
  review:  { row: 2, column: state, holds: "Review button (AppIcon.reviewChanges, accent), 44 pt to tap", optional: "where PR links push PR screens" }
states: [resolving, notFound, open, draft, merged, closed, faded, answered]
rules:
  - An empty optional part collapses. The state column never moves.
  - Meta gives way in this order, the name, then the repo's front. `#N` and the age stay.
  - A bot's PR with someone behind it (the Worker's `requestedBy`: its Linear ticket's owner first) leads with that
    person: the avatar is their picture (Linear's, else GitHub's for their login, else their initials, never the
    bot's), and meta starts "Mona via Atlas", the agent Linear delegated the ticket to, or "Mona via hubot", the
    account that opened it, where the ticket has no delegate. "via …" gives way before the name does. The agent's own
    picture in Linear sits at the avatar's bottom trailing corner, half its size; an agent Linear has no picture of
    has no mark, never initials or the account's picture. A bot's PR with no one behind it is the account alone.
  - Signals wrap whole. Words in status never truncate.
  - The Review button is the one button in a row. With it, meta and signals stop short of the state column.
  - VoiceOver says the state and the whole reference first ("Merged, acme/web#412"), then what the row shows.
  - A long press opens the row's menu: Open, Review changes, Open in GitHub, Copy link, then the swipe's actions.
  - Answered: you approved, requested changes or commented on a PR the list asked of you. It fades from the moment
    GitHub takes it, and stays until the PR closes. "You approved · 3m" says it in words.
antiPatterns:
  - A status anywhere but its part.
  - Any button inside the row but Review.
```

### PR card

```text
name: PRRowCard
purpose: One PR and its tickets set apart in the PR list across iPhone, iPad, and macOS, with a leading semantic triage
  stripe (red/amber/green/merged) and nested Linear issue pills without connector wires.
parts:
  page:   { holds: "Color.groundList under the whole list: #141414 in dark on Mac, systemGroupedBackground on iOS" }
  card:   { holds: "a PrListBlock: the PR row, its Ask AI pill and nested Linear issue pills", ground: groundCard, radius: "Radius.md (14 pt), continuous", edge: "Color.line, a hairline", place: "Space.lg from the screen's sides, Space.sm from the next card" }
  stripe: { holds: "PRStyle.accentStripeWidth (Space.xs) down the leading edge, clipped to the card's corners: semantic triage tone at rest (toneBad/toneWaiting/toneGood/toneMerged), Color.accentColor while selected" }
states: [rest, hovered, selected, faded]
rules:
  - Hovered: the ground lifts by groundHover (AppMotion.press). Selected: the same lift and Color.accentColor stripe
    (AppMotion.swap), and VoiceOver's selected trait.
  - Open PR rows replace competing dual right-hand circles with one calm muted circular `+/-` diff shortcut chip;
    non-open states (Draft, Merged, Closed) keep `PrStateIcon`.
  - Linked Linear tickets render as clean nested inner pills (`groundFill`, `Radius.sm`, hairline) inside the card with
    no tree connector wires, preserving a 44 pt minimum tap height.
  - What is on a card is not clipped to it, so a keyboard focus ring around its PR or a ticket pill is drawn whole.
  - Every measure is a token, and the card has no fixed height: it grows cleanly with Dynamic Type and MacTextSize.
antiPatterns:
  - Noisy tree connector wires between avatar and tickets.
  - Competing loud solid circles on the right edge of open PR queue cards.
```

### Ticket line

```text
name: TicketLine
purpose: The ticket supporting a block's PRs, in Agent Pager's lists and on the PRs tab, and a PR's tickets on its
  page. Quiet, but clearly a tappable object (Tappable objects). The whole line is a button (TicketLink), 44 pt tall at
  least, that opens the ticket: in Linear's app when it is installed, else in a browser sheet over the page, so a look
  at a ticket never leaves the PR.
parts:
  mark:     { column: text + 16, holds: LinearMark, size: 16 }
  key:      { after: mark, font: "appCaption semibold", ink: "Color.ink when openable or offering Connect Linear, else Color.inkQuiet", never truncates }
  title:    { after: key, font: appCaption, lines: 1, gives way first, gone at xxLarge and up }
  owner:    { before: word, holds: "the first name of the person Linear assigns it to", font: appCaption, lines: 1, gives way after the title, gone at xxLarge and up, optional: true }
  word:     { before: circle, holds: Linear's state word, font: appCaption, never truncates }
  circle:   { before: arrow, holds: LinearStateCircle }
  arrow:    { trailing edge, holds: "AppIcon.openExternally when ticket is openable (canonical URL or Linear fallback URL from its key), AppIcon.drillIn when offering Connect Linear, absent when non-tappable", font: "appCaption2 semibold", ink: Color.inkQuiet }
  warnings: { row: 2, aligned: key, holds: "FlowLayout of StatusChip(icon: .ticketWarning, tint: Color.toneBad) for each Linear label matching Settings → Ticket warning labels", optional: true }
rules:
  - One to a block, always last, on the rail.
  - No orange accent, no semibold on the key; its primary ink and trailing arrow mark it as tappable without competing
    with the PR title. Hovered on a pointer device, it highlights on groundHover; pressed, it dims on groundFill.
  - Standalone on a PR page (ObjectReferenceLines, isRowHigh: true): framed in a groundCard surface (Radius.md,
    Color.line hairline, hairlines between rows). When any ticket in the card matches a warning label, the surface
    hairline tints to Color.toneBad at PRStyle.disabledOpacity.
  - Warning chips carry both AppIcon.ticketWarning and the matched label's words in toneBad so warnings never rely on
    colour alone, and appear on both the PR page and PR list rows (One part per thing).
  - VoiceOver says "Linear ticket", the key, any matched warning labels ("Warning: …"), and what Linear has for it,
    then "Opens in Linear".
```

### PR header

```text
name: PRDescriptionView.header
purpose: What the PR is, who it is from and what it is for, at the top of its page.
parts:
  title:   { holds: "the PR's title without the brackets of tickets shown below", font: appTitle3 semibold }
  state:   { holds: PrStateIcon, column: state }
  ref:     { holds: "'repo#N · opened 3 days ago': when it was opened, in the words a comment's date is in; the whole date is its VoiceOver value; 'repo#N' alone where the Worker has not said when", font: appCaption quiet }
  byline:  { holds: "PRByline: PRAvatar and who, and for a bot's PR the person, 'via' and a groundFill capsule with the agent's PRAvatar, its name and '· <login>'", font: appCaption }
  branch:  { holds: "'<branch> → <base>'", font: caption2 monospaced quiet, lines: 1, truncates: middle, starts: under the name }
  tickets: { holds: "ObjectReferenceLines of TicketLine, awaitsLinear false, isRowHigh true, framed as a tappable object card (groundCard, Radius.md, hairline border that tints toneBad when flagged)", optional: true }
  labels:  { holds: "Circular outlined ellipsis button (PRLabelMenuButton, transparent fill, Color.inkQuiet stroke, AppIcon.labelMenu), which opens the repo's labels dropdown popover (Other parts, A PR's labels) and stays first whether the PR has any; then an AI trash StatusChip in toneBad when the summary found the description reads as AI slop, then a StatusChip per non-quick label in its GitHub colour, darkened on light and lightened on dark until it reads at 4.5:1 (GitHubLabelColor), and compact one-tap checkboxes (PRQuickLabelToggle) in a FlowLayout for any repo label matching Settings → Quick labels", optional: "the button goes on a Worker with no labels to change; the chips stay" }
rules:
  - Who: the author's profile name, else their login. A bot's PR leads with the person it was opened for when the
    Worker found one: their face and first name, "via", then the chip. The chip is the agent Linear delegated the
    ticket to, with its name and picture in Linear, then the login that opened the PR: "Mona via Atlas · hubot".
    Without a delegate the chip is the account's picture and "hubot (bot)": "Mona via hubot (bot)". Without a person
    it is the chip alone. At a large text size the chip goes under the person.
  - Tickets are the title's (in brackets), then the branch's, then the description's, as the Worker sends them, with
    Linear's state where it could ask. Without Linear a ticket is its key alone: no "Resolving…" that never resolves.
  - Without Linear on a hosted account that hasn't connected it, the key is followed by "Connect Linear to see this
    ticket", and the line opens Settings at Linear. On a self-hosted Worker, the key alone.
  - AI trash shows only from key lines already on the phone, as the summary card does: the page never asks for them.
antiPatterns:
  - A ticket key both in the title and on a ticket line.
  - A bot shown as if a person wrote the PR.
```

### Toast

```text
name: PRReviewToastView
purpose: A review on its way after its box closed. It follows the review to GitHub's answer, over whatever is open,
  under the nav bar.
parts:
  box:    { holds: "groundCard, Radius.md, hairline, ToastStyle's shadow, ToastStyle.maxWidth at most", place: "top of each screen's safe area, just under the nav bar, centred, Space.lg from the sides" }
  mark:   { holds: "AppIcon.done toneGood, .offline toneWaiting, .problem toneBad" }
  words:  { font: appFootnote semibold, lines: 3, holds: "Submitting review… (Posting comment…), Approved, Changes requested, Comment posted, Saved on this phone…, Review not sent. <why>" }
  bar:    { holds: "ToastStyle.progressHeight along its foot, moving segment while sending, full width and toneGood after GitHub confirms the send", only: "sending, done" }
  retry:  { holds: PRButtonStyle(.secondary), only: failed }
  close:  { holds: AppIcon.close, only: failed }
states: [sending, waitingForNetwork, done, failed]
rules:
  - The box it came from closes at once, read-only while it goes. The review goes through the host's outbox, so it
    survives the app leaving the foreground; a late answer or refusal still reaches the toast.
  - It slides down from ToastStyle.travel above, from under the nav bar, and back up the same way, fading
    (AppMotion.fold); its words, mark and bar change in place (AppMotion.swap). Done stays ToastStyle.dwell, then goes.
    A line's Comment now and a reply go through it too, and it shows over a PR pushed on any tab. Failed stays until Retry or close, and gives the words back to the box. The pending comments are not lost: they
    are on GitHub's pending review or on the device, and with a Worker that has no pending reviews they go back to the PR.
  - Opaque, never glass: glass let the title's words show through its own. One at a time; a new review replaces it.
  - Never over the nav bar: there it covered Back (Jai's feedback, build 305). Each screen of a PR stack, the list's
    included, draws it under its own bar.
  - A review sent from the diff's review bar leaves the diff and its PR for the list, where the toast follows it. A
    line's Comment now stays on the diff.
  - Success and failure each have their .sensoryFeedback.
antiPatterns:
  - A notice under the review bar for a review the toast is following.
  - Red for a review still going: offline is waiting, slow is still sending.
```

### Comment

```text
name: PRComment
purpose: What someone said on a PR. A review tool, not a chat: read as dense as the diff beside it, with room around the words.
parts:
  box:    { holds: .prCard(), radius: Radius.md, border: hairline }
  author: { holds: PRAuthorLine, avatar: 20, login: appFootnote semibold, age: appCaption }
  state:  { holds: StatusChip, tone: "the review's: Approved good, Changes requested bad, Reviewed quiet" }
  body:   { holds: PRCommentText, font: appFootnote, headings: appFootnote semibold }
rules:
  - Words sit PRStyle.inset (12) from the box on every side.
  - Box Radius.md, anything inside it Radius.sm.
antiPatterns:
  - MarkdownText without a font: it falls to 17 pt body.
  - A radius or inset typed in place of PRStyle.
---
name: InlineComposer
purpose: Writing, in place.
parts:
  field:  { holds: ".prField(isFocused:)", font: appFootnote, lines: 3 to 10 }
  cancel: { holds: PRButtonStyle(.plain) }
  other:  { holds: PRButtonStyle(.secondary), optional: true }
  send:   { holds: PRButtonStyle(.primary) }
rules:
  - Buttons sit at the right, send last. Approve stays at the left when its review box opens; Cancel stays at the right.
antiPatterns:
  - A sheet.
```

### Page and block

```text
name: PRPageBlock
purpose: A page of blocks (onboarding, Sign in again, Settings): a block on the page's grey, the width of the screen.
parts:
  header:  { holds: PageHeader, title: appTitle3 semibold, message: appFootnote quiet, once, at the top }
  title:   { holds: PRSectionTitle, optional: true, above the block }
  content: { inset: Space.lg, gap: Space.md, ground: groundCard }
  value:   { holds: PRValueLine, name: appFootnote, value: appFootnote quiet at the right, under the name at large text }
  note:    { holds: PRBlockNote, font: appCaption quiet, under the block, optional: true }
  problem: { holds: ProblemLine, under what it is about }
rules:
  - A field is .prField; a button is PRButtonStyle; a failure is ProblemLine, in place.
  - A destructive button (Delete account, Remove key, Disconnect) is PRButtonStyle(.secondary) tinted toneBad.
  - Whatever comes and goes in a block (a key set, an alert's state) folds in with AppMotion.fold.
antiPatterns:
  - A Form or inset-grouped list for a page of your own.
  - A LabeledContent: its value is body size.
```

### Icon and words

```text
name: IconText
purpose: An icon and its words on one line, wherever the two go together: a signal, a problem, "Key set".
parts:
  icon:  { holds: "AppIcon", slot: "fixed width (Space.lg, grows with the text)", aligned: leading }
  words: { after: icon, gap: Space.xs }
rules:
  - The icon sits on the words' first line (first text baseline).
  - Drawn by `Label(…).labelStyle(.iconText)` or `IconText(_:icon:)`; the font and colour come from around it.
antiPatterns:
  - HStack { Image; Text } with its own spacing or padding.
  - A list's default Label style, which puts the icon in a wide column of its own.
```

### Buttons and chips

```text
name: PRButtonStyle
purpose: Every button on a row or screen, with a calm CTA hierarchy.
rules:
  - Primary for the one dominant action on a screen (Review changes at PRStyle.primaryControlHeight, Save, Sign in).
  - Tinted for semantic non-primary actions (Merge in toneGood, Approve in toneGood, Request changes in toneBad,
    destructive Settings buttons in toneBad): tint fill at PRStyle.toneGroundOpacity + semantic hairline border.
  - Neutral for quiet utility controls (Comment, description actions, Refresh, Sign out): groundFill + Color.line
    hairline + Color.ink text.
  - Secondary for accent-tinted supporting controls (Key line Explain / Add to review / Reviewed): groundFill + hairline.
  - Chosen for a standing choice (your review in PRReviewBar): tint fill + focusRing semantic border.
  - Plain for Cancel and inline text actions.
  - Corner Radius.sm (10 pt), height PRStyle.controlHeight (36 pt) or PRStyle.primaryControlHeight (44 pt), words appFootnote semibold.
  - The style lays out an icon and its words as `.iconText` does; a caller never sets a label style. Icon alone is
    `PRButtonStyle(_, iconOnly: true)`.
antiPatterns:
  - .bordered, .borderedProminent or .glassProminent on content. Glass only over the diff.
  - Multiple solid primary buttons competing on the same screen.
---
name: PRReviewBar
purpose: Approve, Request changes and Comment, wherever a review is sent: a PR's page and under its diff.
parts:
  buttons: { holds: "PRButtonStyle, words from the sides PRStyle.barButtonInset", widths: equal, gap: Space.sm }
  icons:   { holds: "AppIcon.reviewApproved, .reviewChangesRequested, .reviewCommented", label: "the words, for VoiceOver" }
rules:
  - One bar across the width of the content it sits in (the page's cards; the diff's column), each button the same width.
  - The bar and composer buttons have zero horizontal hit outset. The gaps have their own neutral tap areas so
    touch targeting cannot select a nearby button.
  - When one button's words don't fit its share, every button shows its icon instead, together.
  - Approve and Request changes use PRButtonStyle(.tinted) (toneGood / toneBad); Comment uses PRButtonStyle(.neutral)
    so none shouts over the primary coral Review changes CTA. The author sees Comment alone.
  - Your standing review (Approved, Changes requested) is chosen: its icon and what you did ("Approved"), with
    `.isSelected`. It shows the moment you send it, ahead of the Worker. A tap opens its box again.
  - What a button opens (PRReviewComposer) opens in place: under the bar on the page, in the bar's place under the diff.
  - The Request changes composer shows a Request changes heading and uses the toneBad tint.
  - On the page it sits under `PRChangesCard`, both straight after the header: above the fold on a phone, before the PR
    at a glance, the status and the description.
  - What GitHub said (`PRNoticeText`) is under the bar on the diff, and under the status on the page, by Merge.
  - Under the diff it leaves with the bars as you read down, and returns with them.
antiPatterns:
  - A second way to send a review. The diff and the page share this one.
---
name: StatusChip
purpose: State words outside lists (a review's state on its comment, a label, Outdated, Pending) and ticket warning chips.
parts: { icon: "optional AppIcon before the words", words: appCaption2 semibold, ground: "its tone at PRStyle.toneGroundOpacity", border: "its tone at PRStyle.chipBorderOpacity, hairline", shape: capsule }
```

### Other parts

- **Requested changes sub-box (`PrChangeRequestBox`) & detail card (`PRChangeRequestCard`):** When the viewer has a
  standing `CHANGES_REQUESTED` review on an open PR, the list row replaces the plain red line with `PrChangeRequestBox`
  — a compact inset box on `Color.groundCard` (never `Color.groundFill`, keeping WCAG AA dark-mode contrast for
  `toneBad` and `toneWaiting`), bordered with `Color.line` (`PRStyle.hairline`) at `Radius.sm`, and marked with a
  semantic `PRStyle.stackRailWidth` leading rail (`toneGood` addressed, `toneBad` waiting or not addressed,
  `toneWaiting` re-requested / checking / partly fixed / unclear, `inkQuiet` failed). Inside are up to three `IconText` lines:
  `Requested changes · <age>`, `Re-requested · <age>` (or `Waiting for updates`), and the AI verdict line
  (`Checking updates…`, `Changes addressed`, `Partly fixed`, `Not addressed`, or `Could not determine`).
  On the PR detail page, `PRChangeRequestCard` (`.prCard()`, `PRStyle.inset`) sits directly under `PRPendingList`.
  Its header pairs `Your requested changes` with `Recheck` (`PRButtonStyle(.secondary)`) when a check is available.
  The timeline runs from `You requested changes` to `Review requested again`, each with its age. The second row
  appears only for a current re-request. The AI verdict bar shows `AI · <age>` and a short summary underneath.
  Pending and failed checks show `Check pending` in `toneWaiting` and `Check failed` in `toneBad`. A completed check shows
  `Your requested points` beside `N of M fixed`, followed by rows with a status rail, note and `StatusChip`
  (`Fixed`, `Replied`, `Still open`, or `Unclear`). Rows stack vertically at accessibility text sizes.
  Every point fixed gives `Changes addressed`, some fixed gives `Partly fixed`, and none fixed with an open or
  replied point gives `Not addressed`. Empty or entirely unclear results give `Could not determine`.
- **Ticket warning labels:** Settings → Ticket warning labels (`TicketWarningLabelsSection`, backed by
  `PRTicketWarningLabels`), empty by default so no team or company convention is built into the app. Each rule matches
  a Linear ticket label case-insensitively by `Contains` (default, so a phrase catches emoji-prefixed or compound
  labels) or `Exact`. Labels observed on the user's Linear tickets (`PRSeenTicketLabels`) appear below as one-tap
  quick-add chips. Any ticket carrying a matching label shows a compact `StatusChip(icon: .ticketWarning, tint: .toneBad)`
  directly under the ticket line on both PR list rows and the PR detail header.

- **A panel from the right:** `sidePanel`, over the page, dimming it with `Color.scrim`; a tap on the dim or a swipe
  right closes it. In place: no sheet. A diff's Files and Key lines (`PRNavigator`) use it. It opens on Key lines when
  the PR offers them, else on Files. Where a regular width has room (`PanelStyle`), the diff's panel is a column beside
  the code instead, open until its button puts it away, and a pick in it keeps it open.
- **A PR's labels:** `PRLabelsPanel`, in a dropdown `.popover` (`presentationCompactAdaptation(.popover)`) anchored to
  the circular outlined ellipsis button (`PRLabelMenuButton`) in the header, the same on the phone, the iPad and the
  Mac. A heading (Labels, `appSubheadline` semibold) with Close, a `.prField` that narrows the list by a label's name or
  what it is for, then the repo's labels, a row each, a hairline between: its checkbox first (`AppIcon.taskDone` /
  `AppIcon.taskOpen`), its colour dot (`PRStyle.labelDotSize`) in the readable GitHub colour, its name
  (`appFootnote` medium), and what it is for under it (`appCaption`, quiet). A tap on a row puts the label on the PR or
  takes it off: the checkbox and the header change at once, the change goes as any write does, and one GitHub refuses is
  put back with GitHub's words (`appFootnote`, `toneBad`). VoiceOver reads a row "bug, on" or "bug, off". Where the
  person can't change the repo's labels the rows are read and not pressed, under "You can't change labels on this
  repo." (`appCaption`, quiet). While they are read: a spinner and "Reading the labels…"; with none, "This repo has
  no labels"; a failed read, its reason and Try again; with no network, a line in `toneWaiting`. A Worker with no
  labels route says "Labels can't be changed here.", and the header's button goes. Repo labels matching Settings → Quick
  labels (`QuickLabelsSection`, exact name or prefix rules, empty by default) appear directly on the PR header as
  one-tap checkboxes (`PRQuickLabelToggle`) without opening the popover.
- **A pending comment:** `PRPendingCard`, a card (`prCard`) for one comment of the review not submitted yet, GitHub's or
  the device's: a `StatusChip` "Pending" in `toneWaiting` (and "Outdated" where GitHub says so), then Edit and Delete
  (`PRButtonStyle(.plain)`), then the words (`PRCommentText`). Edit opens the words in the card's own `InlineComposer`,
  with Save, as the description's does. It is saved on the device and shown at once, then sent to GitHub's pending
  review. One GitHub refused keeps its words and says why under them (`appFootnote`, `toneBad`), with Try again and,
  for a line comment, Add to the file instead (`PRButtonStyle(.secondary)`). When GitHub refuses one, and when its box
  closes, the diff brings its card whole into view, its foot above the room kept under the code for the floating
  controls (`DiffStyle.controlsClearance`, on the phone, the iPad and the Mac). It sits under its line in the diff, or
  under the thread it replies to; one with no line in the diff (on a file, outdated) is listed on the PR's page under
  the review bar (`PRPendingList`, "Pending comments · N"), with its path. Over the review bar and in its box,
  "N pending comments will go with your review" (`appFootnote`, `toneWaiting`) counts GitHub's too, and a line in
  `toneBad` says what will not go. The line box's button is always "Add to review": GitHub holds the one review. (With
  a Worker that has no pending reviews, comments wait on the device, and the first one's button is "Start review".)
- **A key line:** in Key lines, a card of its own (`PRKeyLineRow`, `.prCard()`) on the list's page
  (`Color.groundList`), `Space.sm` from the next, so one ends where the next begins in dark as in light. On it: a
  heading (its tick first, where a file's viewed mark is in Files; its kind as a `StatusChip`: Risk in `toneBad`,
  Decision and Logic quiet; then three icons a finger wide, last, away from the tick: Copy, `AppIcon.copy`, which
  copies why it matters; Add to review, `AppIcon.compose`; and Explain, `AppIcon.askAI`, which asks Ask AI to explain
  that line), then its path and line on a line of their own (`appCaption` monospaced, quiet, cut in the middle so
  the file's name and the line stay), then why it matters across the whole card, copied from its long-press menu
  too. In the largest text the three icons have a line of their own under the tick and the kind. A tap anywhere but a
  control shows the line. The list reads down to the tab bar: its last line is
  never under a bar or a blur (`PRKitKeyLinesPanelUITests`, `PRKeyLineRowRenderingTests`). Its note under the
  line in the diff (`PRKeyLineNote`): the kind on top with Copy and Close at the far end (icons, quiet), the why
  (selectable), then Explain and Add to review on the left and Reviewed on the right, as `PRButtonStyle(.secondary)`
  buttons: their words while all fit, then Explain's icon with the others' words, then icons alone. The note stays on
  screen while the code scrolls sideways, as threads and file headers do. In the diff every key line is marked, not
  only the one being looked at: its number cell tinted with the accent (`DiffStyle.keyLineCell`) with an accent edge
  (`DiffStyle.keyLineMark`, `PRStyle.accentStripeWidth`) and its numbers bold in ink, and its row keeps its own
  ground; the open note has the same accent bar down its row's leading edge, running on from the cell's edge. The
  accent marks, and never colours words: small words in it, or white on it, read at 3.3:1 in light, and ink on the
  tinted cell reads at 7:1 or more on any row. VoiceOver hears "key line" on each, "key line, selected" on
  the one with its note open.
- **The key lines strip:** `PRKeyLinesStrip`, pinned at the top of the diff once there are key lines, on
  `Color.groundCard` with a hairline under it: "Key lines" in ink with an accent square (regular width only), then a
  pill per key line in the diff's order (its line number, semibold; its file's name; "· " and its kind; a `Color.line`
  capsule, 44 pt to tap), then "N of M reviewed" (`appCaption`; "N/M" at compact width). Every word in the strip is
  ink, 4.5:1 or more on its ground in light and dark: quiet ink reads at 3.4:1 on white. Once key lines carry a
  severity, a pill will say it in its words (Blocker, Should fix, Nit, By design) in the kind's place; none do yet
  (`PRKeyLines.Item` has no severity), so every pill says its kind. A tap on a pill shows its line and note. A
  reviewed line's words fade as in Key lines (`PRKeyLineReviewedStyle`, raised under Increase Contrast); the one being
  looked at is ringed and tinted in the accent and scrolled into view, also when the strip appears with it open.
  VoiceOver reads a pill as "Key line 1 of 2, CheckoutError.tsx line 9, Risk", its value "reviewed" or "not
  reviewed". On the phone and iPad the table pins it with the file header, right above it (`DiffPinnedLayout`'s
  `stripHeight`): under the bars, and with the bars gone up under the clock and below an iPad window's controls at
  once, its fill reaching behind the clock in the header's place. On the Mac it is a row above the table. At an accessibility text size it steps aside unless width and height are
  both regular (`PRKeyLinesStrip.isShown`): at compact width (a phone, or an iPad in Slide Over or a narrow split) a
  pill is wider than half the window, at compact height (a phone on its side, a Plus or Pro Max too) there is less
  room still, and either way the code kept only a few lines under the bars, header, stepper and review bar. The
  stepper and the Key lines list reach every key line. VoiceOver reaches the strip before the diff's rows, and the
  status bar's tap still takes the diff to its top.
- **A key line into the review:** Add to review, on a key line of any kind, shows the line and opens its comment box
  (`InlineComposer`, under the code) with the key line's words in it, unless words are waiting there. Nothing is kept
  until the box's own Add to review, which keeps them as a pending comment like any other (A pending comment); on a
  Worker with no pending reviews, as a comment waiting on the device. The control reads "Add to review" before and
  after (`PRKeyLineAddButton`): once the review has a pending comment on that line, GitHub's or the device's, its
  icon is `AppIcon.done`, and a press shows that comment and adds none. For a line the diff does not show, the same
  box opens under "This line isn't in the diff, so the comment goes on the file." (`appCaption`, quiet), and the
  comment is kept on the file, its words starting "Line N: "; it is then listed on the PR's page, where a press of
  the ticked control goes. With no pending reviews such a line has no Add to review.
- **A PR at a glance:** `PRKeyLinesSummaryCard`, a card (`prCard`) above the key lines, and on a PR's page under its
  review buttons as one of the page's cards, when the PR's key lines are already on the phone: the page never
  asks for them. Up to five parts, `Space.md` apart:
  its risk and why, the bugs found (each a tap to its line), whether it meets its Linear ticket, whether its
  description reads as AI slop, and what it does. Each
  part has a heading, an icon and words through `IconText`'s line, `appSubheadline` semibold: the risk's
  `AppIcon.risk` in `toneBad` (high) or `toneWaiting` (medium), `.riskLow` in `toneGood`; `.ok` in `toneGood` for "No
  bugs found", `.bugsFound` in `toneBad` when there are some; `.requirementsMet` in `toneGood` for "Requirements fit"
  (nothing under it), `.requirementsMismatch` in `toneBad` for "Requirements mismatch" with each gap a bullet, and
  `.requirementsUnchecked`, quiet, when the PR names several tickets; no part when it names none; `.aiSlop` in
  `toneBad` over "Reads as AI slop" with each tell a bullet, only when the description reads so; `.whatItDoes`,
  quiet, over "What this does". Under a heading every line is `appFootnote` in the
  words' column, and a bullet's dot sits in the icons' column, so a second line stays under the first. No emoji: a
  heading's colour is its icon's tone.
- **A description's actions:** Explain (`AppIcon.explainPR`, which asks Ask AI to sum up and explain the whole PR;
  only where Ask AI is on), Rewrite (`.rewriteDescription`) and Edit (`.editDescription`), as
  `PRButtonStyle(.secondary, iconOnly: true)` buttons `Space.lg` apart, in a row at the top of the description's card
  with a divider under it: never over the words, where a tap meant for the text lands on one. A description that opens
  on a heading has that heading at the row's start, in its Markdown heading font, and no divider.
  Rewrite and Edit each ask first in a confirmation dialog; Explain opens the chat at once.
- **A PR's link:** a long press on a PR's row, and on Open in GitHub in a PR's bar (a click and hold on the Mac),
  offers Copy link; the bar's also offers Share. A tap on Open in GitHub still opens it.
- **A key line's tick:** `PRKeyLineCheck`, the circle a file's viewed mark is (`PRCheckCircle`: an empty ring, quiet,
  or a filled tick in `toneGood`), first in its heading in Key lines, 44 pt to tap; in the note it is the
  Reviewed button (`PRKeyLineReviewedButton`), with the same circle: its word is "Reviewed" ticked or not, and when
  reviewed its circle and label turn `toneGood` and fade with the note body text to `PRStyle.doneOpacity` in one
  `AppMotion.swap` transition (no animation under Reduce Motion; accessible opacity floors of 0.65 body / 0.80 label
  under Increase Contrast), moving nothing. The done ticks in Key lines rows and
  the Files list stay at full brightness. A square is a task in someone's Markdown, never this. A ticked line's words
  fade to `PRStyle.doneOpacity` and its controls stay, and the list says how many are reviewed. Previous and Next pass
  over ticked lines until all are ticked. Ticks are the Worker's, by head, so each device shows the same ones and a new
  commit starts again (docs/api.md, "Reviewed key lines").
- **A PR's checks:** each check once, as the Worker sends them (a check run again is its latest run). A name two
  workflows share says its workflow after it, quieter: "detect-changes · Test Coverage". A job's matrix legs ("visual
  proof (web 1/8)") are one line under the job's name with their count and their worst state ("visual proof · 8
  legs"), opening to the job's own check and each leg; one with a failing leg opens by itself
  (`PullRequestDetail.checkGroups`).
- **Markdown:** `MarkdownText` draws GitHub's flavour everywhere words are written: headings, nested and task lists
  (a description's tasks tick), quotes, rules, and bold, italic, strikethrough, `code` and links inline. A table is one
  grid, its header on `groundFill`, a hairline between rows, columns aligned as written; wider than the text it
  scrolls sideways, and a cell wraps at `MarkdownStyle.tableCellMaxWidth`. Fenced code scrolls sideways in the diff
  font. An image fits the width up to `MarkdownStyle.imageMaxHeight`, its alt text while it loads or when it can't be
  read. `<details>` is a fold that opens in place under its summary. Other HTML is dropped, keeping its words.
- **Room for the code:** on the phone the nav bar and tab bar leave as you scroll down and return as you scroll up, or
  when the keyboard goes. The diff runs under them, so they never move it. They never stay gone with no way back: they
  return at the top, when there is nothing to scroll, when a file folds or opens, on a tap of the status bar or below
  the last line, and when the diff comes back on screen. The edge swipe goes back to the PR while they are gone.
  `DiffBars` is the rule.

### Ask AI at work

```text
name: PRAskActivity
purpose: A PR's Ask AI chat when still going, answered and unread, or already active on that PR (hydrated on PR open
  without requiring the user to open the Ask sheet first). One per PR, any number at once, kept while the app runs.
parts:
  button: { holds: "the PR's Ask AI: the accent's prominent glass whenever a chat exists (symbol pulsing while working, badge 1 while answered unread, solid highlight when active); plain otherwise", place: "the PR's and its diff's toolbar" }
  bar:    { holds: "PRAskStatusMark, the agent's words (appFootnote semibold), Answer ready, or Active chat, plus Ask AI (appCaption quiet)", place: "the tab bar's bottom accessory on iOS 26.1+ (and window footer on macOS), while a PR with a chat is on top of the PRs tab; nowhere else" }
  line:   { holds: "PRAskStatusMark in the state column's width, the words (appCaption semibold), Ask AI (appCaption quiet)", place: "its PR row's rail while working or answered unread, above the tickets, 44 pt tall at least" }
  mark:   { holds: "a small spinner while it works; AppIcon.done toneGood once it answered unread; AppIcon.awaitingReply accentColor for an active chat" }
rules:
  - The bar and the line open the chat: the bar over the PR on screen, the line by opening its PR with the sheet over it.
  - Opening a PR hydrates its Ask chat state (from cache immediately, then live) so an existing or working chat shows
    its highlighted toolbar button and lower status bar before tapping Ask AI.
  - The model reads a chat whose sheet closed while it worked, as the sheet did, until it answers. Opening the chat
    reads an unread answer (clearing its badge and list row) while keeping the PR's highlighted button and Active chat
    bar.
  - Its words change in place (AppMotion.swap); the line folds in and out (AppMotion.fold).
antiPatterns:
  - A bar for another PR's chat: each PR's chat shows on its own pages and its own row.
  - Red or amber for a chat at work: working is the spinner, answered is green.
```

## Do's and Don'ts

- **Don't** type a number, colour or curve in a view. Use the token, or name it in `Metrics.swift`.
- **Don't** write a near-copy of a part. Extend the part.
- **Don't** put a status anywhere but its part.
- **Don't** use the accent for a link in a row. Position says it is a link.
- **Don't** add lines, boxes or shadows beyond the boundaries in Layout.
- **Don't** use the system's colours (`.green`, `.orange`, `.red`) for a state. Use its tone.
- **Don't** use `.bordered`, `.borderedProminent` or `.textFieldStyle(.roundedBorder)`. They read as stock.
- **Don't** use a list's swipe for a row: rows sit in a plain stack. `PRSwipeRow` is the one swipe, and it pans only
  sideways: right shows Review changes, left Remove me.
- **Don't** switch a PR and its diff in place. The diff is pushed, so Back is always one screen.
- **Don't** put glass on content. On a PR's screens it is for the controls that float over the diff: the panel button
  and the key line stepper.
- **Do** say a repo filter is on, under the switch: a filter can hide most of a list.
- **Do** check every screen in light, dark and large text (Checking).

`PrListState` is an enum from one function, so a state can't be a free word or colour. `PrListBlock`,
`PullRequestLine` and `TicketLine` are the only places a PR or ticket is laid out.

## Motion

Polish is part of done. A screen that jumps is unfinished.

- Anything that opens, closes or arrives animates, with `AppMotion`: `.fold` for opening, closing and arriving, `.swap`
  for one state replacing another and a picture arriving, `.press` for a press or focus, `.screen` for a Mac screen.
  SwiftUI does not animate a state change unless asked, so an unwrapped change simply jumps.
- Folding goes through `FoldSet`, whose toggle animates. Don't hold fold state in a plain `@State` Bool.
- Inserted content uses `.transition(.fold)`. UIKit rows use `insertRows`, `performBatchUpdates` or a cross-dissolve,
  not a bare `reloadData()`.
- Navigation pushes keep their animation.
- A success worth noticing gets `.sensoryFeedback`.

## In place first

Open things where the eye already is. A comment box on a diff line goes above the keyboard, with its line just over
it; a reply in its thread; an action's box under its button; a failure under what failed. Use a sheet only for a real
detour (Ask AI, Delete account).

## Checking

- SwiftLint's `design_font`, `design_colour`, `design_space`, `design_corner`, `design_motion` and `design_symbols`
  rules (`.swiftlint.yml`, run by `make lint-ios` and `make lint-prkit`): no font size, colour, padding, gap, corner,
  animation or SF Symbol name typed in a view outside PRKitDesign; a symbol is its meaning in `AppIcon`. Both
  `make lint-ios` and `make lint-prkit` also run the typography and scaling linter (`app/Tools/design/type-check.mjs`
  and its unit tests), which enforces DESIGN.md's type levels, weights, Dynamic Type / `MacTextSize` parity,
  non-static `ChatTheme`, complete `ChatTypography` roles, and macOS window scaling. `make lint-ios` also runs
  `make -C app design-check`. A real exception is `// swiftlint:disable:next design_<rule> - <why>` (and
  `// type-check: allow <why>` for the typography linter); a file waiting on other work is in that rule's `excluded`
  list. AppIcon's raw values are unique, so the compiler refuses two meanings on one symbol: give the new meaning its
  own symbol, or use the existing case if it is the same meaning.
- `make test-ui-ios` keeps each UI test's pictures in its result bundle (`app/build/results/PRHubUITests.xcresult`;
  CI uploads it). Look at them before calling UI work done; an agent reads the images, it doesn't count on a script to
  judge them.
- A screenshot cannot show motion. Record the Simulator (`xcrun simctl io <udid> recordVideo <file>`) while the UI
  tests or you drive the change, and look at frames from the recording.
