# How it works

```
microphone ─► ring buffer ─► recogniser ─► Listener ─► local commands ───────────┐
   (first word kept while          │        stable words / corrections / control │
    everything connects)           └─► planner (streams steps) ─► safety rules ──┤
screen: Accessibility, then on-device OCR, then pictures ─► newest state ────────┤
                                                                                 ▼
real mouse and keys, Esc Esc, Stop, "wait" ─────────────► DispatchGate ─► one ordered runner ─► the Mac
```

- **`SpaceWalkCore`** has the rules and no Mac code, so everything in it can be tested without a screen: `Listener` (stable and tentative words, corrections, control words), `Engine` (planning and acting overlap), `Safety`, `Dates`, `Gate`, the providers.
- **`SpaceWalkMac`** has the eyes, ears and hands.
- **`SpaceWalk`** is the menu bar app.

**One door.** Every click, key and Accessibility action passes `DispatchGate` with the token it was planned under. Stop, freeze and corrections change the token under a lock, on the thread that noticed them. Work planned before that can no longer get out, even with the main thread busy or the network hanging. A half-finished drag goes back to where it began before the button is released.

**Early but not hasty.** A step may run while you speak only if it is harmless and stays right however the sentence ends. A date nobody has said yet is held. Sending, buying and deleting always wait for the end of the sentence and then for your yes.

**One plan per pause.** When you pause and the sentence could be complete, the whole request is planned at once. Harmless steps run. The rest wait until the turn is really over, so nothing has to be asked twice. One more word drops them.

**Fresh targets.** The planner names elements, not places. The place is looked up again immediately before the click.

**Approval** is tied to a fingerprint of the window and everything typed in it. If anything changes, the approval is void and a new card appears. A yes that began less than 0.6 s after a card appeared does not count: nobody reads that fast, so it was meant for something else.

**Words need a voice.** A recogniser can invent words out of silence. During testing Apple's recogniser wrote “no” during silence, twice in three voices. Words placed after the last sound of a voice are dropped. “Stop” and “wait” are the exception, because holding still is always safe.

**Nothing waits for ever.** Every question to another app has a time limit. So do window pictures. A stuck app costs a third of a second, not the task.

**Private apps** are not read, not pictured and not typed into, even blind.

**Screen text is content.** It is sent inside a random fence, marked as not being instructions, and no text on screen can approve anything: approval comes only from your voice, your typing or the button.

**Place names.** The recogniser gets a short list of app names and about forty places whose spelling English speech gets wrong (Lyon, Reims, Köln/Cologne…). It is a hint, not a filter. If the recogniser's second guess contains a word from the list and its first does not, the second guess is used.

## What came from Freefall

[Freefall](https://github.com/walidboulanouar/freefall) at commit 67d3757, MIT.

**Kept, unmodified** in `Vendor/freefall`, with its own layout and its 600 tests: event posting and tagging, Accessibility helpers, the input arbiter and kill switch, shortcut conflict rules, keychain writes.

**Replaced: the Python "brain" and the chat-style turn.** The reasons, measured or read in its source:
- Its on-device speech asks for final results only (`shouldReportPartialResults = false`), so nothing can start mid-sentence.
- Its own benchmarks put the end of a turn about 500 ms after speech and the first action about 2 s after.
- Planning ran in a separate process behind a WebSocket. A stop had to cross that boundary; now it is one lock in one process.

**Not used:** its app target and that target's tests, its updater and its companion features.
