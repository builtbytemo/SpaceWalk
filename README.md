# SpaceWalk

A voice assistant that lives in the Mac menu bar. Click once, talk, and it acts while you are still speaking. Change your mind and it follows. Touch the mouse and it lets go.

- **Your own keys:** OpenAI, Gemini, Anthropic, OpenRouter, or any OpenAI-compatible address. There is no server in between.
- **Or no key:** Apple's on-device model and on-device speech, offline (macOS 26 or newer).
- **macOS 14 Sonoma or newer.** Tested only on macOS 27; see [what is verified](docs/CAPABILITIES.md).

**[Watch the demo](docs/demo.mp4)** (24 s, real time, with sound). It is the real app with Apple's on-device model and a practice train app. A recorded voice takes the microphone's place. It is the third take: the first film was cut short, and in the second the model filled in a field wrongly. The [benchmark](docs/BENCHMARKS.md) says how often each task works.

## Build

You need Command Line Tools (`xcode-select --install`). Xcode is not needed.

```bash
scripts/build_app.sh
```

This makes `build/SpaceWalk.app` and `build/SpaceWalk-0.1.10.dmg`. If you plan to build more than once, run this first, a single time:

```bash
scripts/setup_signing.sh
```

It makes a signing certificate in your Keychain, so macOS keeps SpaceWalk's permissions from one build to the next. Move the app to Applications before you open it. [How permissions and keys survive updates](docs/SIGNING.md).

## First start

1. Open the app. Setup asks which model to use and tests your key.
2. Allow Accessibility, Screen Recording and the microphone. Each has a **Try it** button that really uses it. Without the microphone you can type.
3. Click the menu bar icon, or press the shortcut, and speak.

| To do this | Say, press or click |
|---|---|
| Start, tuck away, bring back | menu bar icon, or ⌃⌥Space (Setup moves it if macOS already uses it) |
| Freeze / go on | "wait" / "continue" |
| Stop the task | "stop", the square while working, or Esc twice within a second |
| Move the widget | drag it from anywhere on the bar; right-click → Move Back to Top |
| Take over | move the mouse, click or type |
| Mute | "mute", the four mic bars, or ⌘D |
| Type instead | click the prompt and press Return to send |
| Remove drawings | "clear the drawings", or the X on one |
| End the session | right-click the widget → End Session, the square while idle, or "end session" |

Before it sends, publishes, buys, permanently deletes, shares or changes security settings, it shows exactly what will happen and waits. No answer means no.

## Test

```bash
scripts/test.sh
```

The benchmark drives small practice apps, never your own. It moves the real pointer, waits until nobody has touched the Mac for a minute, and throws away a try if someone does.

```bash
scripts/build_lab.sh
```

```bash
swift run spacewalk-bench run local --trials 3
```

```bash
python3 scripts/report.py
```

## Read more

- [Providers and keys](docs/PROVIDERS.md)
- [Capability map: what is verified, partial, blocked or untested](docs/CAPABILITIES.md)
- [Benchmark report](docs/BENCHMARKS.md)
- [How it works, and what came from Freefall](docs/ARCHITECTURE.md)
- [Third-party notices](THIRD_PARTY_NOTICES.md)

## Licence

[MIT](LICENSE). The parts in `Vendor/freefall` come from Freefall and keep [their own MIT licence](Vendor/freefall/LICENSE).
