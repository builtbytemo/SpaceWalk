# Capability map

What OpenAI documents for Skydive on the Mac ([overview](https://openai.com/index/meet-skydive/), [help guide](https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows)), where SpaceWalk does it, and how it was checked. SpaceWalk is not made by, or connected to, OpenAI.

- **Verified**: ran on this Mac and the result was checked.
- **Partial**: works, with the limit named.
- **Blocked**: needs something only you can give, such as a key or a permission.
- **Untested**: built, never run in the real situation.

Tests are in `Tests/`. Names in `code` starting with a practice app are benchmark scenarios; how often each worked is in [BENCHMARKS.md](BENCHMARKS.md).

## See, talk, act

| Skydive | SpaceWalk | Check | Status |
|---|---|---|---|
| Sees the current screen | `ScreenReader`, on-device OCR, window pictures | `textInPicturesIsReadOnThisMac`; every scenario | Verified with practice apps. **Partial** for real apps: only a few were read, none were driven |
| Clicks, types, scrolls, drags, uses menus, opens apps | `Hands` | `chart-*`, `files-*`, `set-*`, `letter-*` | Verified in practice apps |
| Starts while you are still talking | `Listener`, `Engine` | `trainRequestActsMidSentenceAndFollowsTheCorrection`, `train-correction` | Verified |
| Change your mind mid-task | intent revisions, date-only reopening | `aNewDateKeepsTheOtherFields`, `train-two-changes`, `train-new-place` | Verified |
| Points at things, draws circles, arrows and notes | `Ink` | `chart-where`, `train-cheapest` | **Partial**: checked, and visible in the [demo](demo.mp4) over a practice app; not tried over real apps |
| “Where is…” points; “do it for me” acts | verb rules in `Engine` | `chart-guide-then-do` | Verified with the simulated planner; the on-device model often gets it wrong |
| Listens through the microphone | `Ears` | recorded speech takes the microphone's place | **Blocked**: macOS has not been asked for the microphone |
| Speaks its answers | `Voice` | – | **Untested** by ear |
| Voice and typing in one session, ⌘D | `Overlay` | `letter-fix-recipient` mixes both | Verified for the engine; the key press itself is **untested** |

## Control

| Skydive | SpaceWalk | Check | Status |
|---|---|---|---|
| Your mouse and keys win | `InputWatch` | `movingTheMouseWhileItWorksTakesOver`, `chart-takeover` | Verified |
| Stop button, Esc twice within a second | `DispatchGate` | `gateIsShutAfterStopFromAnyThread`, `stop-button-typing`, `stop-escape-network-hung` | Verified |
| Stop by voice | `Listener` | `stop-by-voice`, `note-dictated-stop` | Verified with recorded speech |
| “Wait”, then “continue” looks again | `Engine` | `train-wait-continue` | Verified |
| Asks before sending, buying, deleting and similar | `Safety`, approval card | `letter-*`, `files-delete*`, `connectionDropDuringSubmissionNeverSendsTwice` | Verified, including silence, “no”, changed content and a dropped connection |
| Leaves passwords to you | `Safety` | `passwordsAreLeftToTheUser`, `aSpokenPasswordNeverLandsInAnotherField`, `set-password` | Verified after a late fix; see the end of the report |
| Ignores orders written on the screen | fenced content, `Safety` | `note-hostile-text` | Verified for one attack; no defence of this kind is complete |
| Deliberate, Balanced, Fast | rest between steps | setting is stored and applied | **Partial**: the feel was not judged |
| Custom instructions | `Prompt` | – | **Untested** with a real cloud model |

## App

| Skydive | SpaceWalk | Check | Status |
|---|---|---|---|
| Overlay at the top centre, draggable to the top corners, minimise | `Overlay` | screenshots of every state | Verified, except dragging: **untested** |
| Overlay colours | Settings › Behaviour | screenshot | Verified |
| Shortcut you can change | `HotKey` | `shortcutsThatMacOSUsesAreRefused` | Verified for conflicts; pressing it is **untested** |
| Start from an icon | menu bar icon; opening the app again | activation timing | Verified. No Dock icon, by design |
| Mute | overlay, “mute” | `approvalWordsOnlyCountDuringApproval` covers the words | **Partial** |
| Clear drawings | by voice, X on hover | words are tested | **Partial**: the X is **untested** |
| Permissions setup | `Onboarding` | screenshots | **Partial**: allowing them from a clean Mac is **untested** |
| Open at login | `SMAppService` | – | **Untested**, so as not to change your login items |

## Not the same as Skydive

- **No account, plan or usage limits.** SpaceWalk shows estimated cost instead.
- **No “Send feedback”.** There is nobody to send it to.
- **No Windows version.**

## Beyond Skydive

| | Check | Status |
|---|---|---|
| Your own keys: OpenAI, Gemini, Anthropic, OpenRouter, compatible servers | `ProviderTests`, against a mock server | **Blocked** for real services: no keys |
| Live voice sessions (OpenAI, Gemini) | `openAILiveKeepsOneConnectionAndDropsCancelledAnswers`, `geminiLiveActsThroughOneTool` | **Blocked** for real services: no keys |
| Local OpenAI-compatible server (Ollama, LM Studio) | mock server | **Untested**: none is installed here |
| Everything on this Mac, no key | full benchmark | **Partial**: runs end to end; the model is too weak to rely on, see the report |
| Local-only refuses to start if anything would leave | `aLeakyLocalProfileRefusesToStart`, `localOnlyFailsClosed` | Verified |
| Keys only in the Keychain, never in an error or a redirect | `keysLiveInTheKeychainOnly`, `failuresArePlainAndNeverShowTheKey`, `aRedirectNeverCarriesTheKeyAway` | Verified |
| Private apps are never read, sent or typed into | `aPrivateAppIsNeverTypedIntoBlind`, `private-app` | Verified with a practice app marked private; not tried with a real password manager |
| macOS 14 and 15 | built for 14.0; newer frameworks are optional | **Untested**: only macOS 27 was available |

## What still needs a live run

1. One API key per provider you want: **Test connection**, then `swift run -c release spacewalk-bench run openai` (or `gemini`, `anthropic`, `openrouter`) and `python3 scripts/report.py`. It sends the practice apps' text to that provider and costs money.
2. The microphone: allow it, then say the train sentence in a normal room.
3. A Mac with macOS 14 or 15.
4. Real apps of yours, starting with something harmless.
