# SpaceWalk 0.1.10 audit follow-up

Run `scripts/test.sh` from the repository root. AuditProbe and DepthProbe cover the original reproduced cases. ReleaseTests exercises additional integration paths with loopback HTTP and WebSocket providers. ReleaseBoundaryTests covers model pricing, origin changes, numeric extremes and oversized windows. The fake desktop records actions without sending them to the user's apps.

The IDs below correspond to the 63 findings in the 0.1.9 review. Changes listed here describe implementation coverage. The suite cannot establish live provider accuracy or prove behavior in every third-party app.

| Findings | Change | Validation and remaining checks |
|---|---|---|
| SW-01–02 | Bind custom accounts to provider, normalized origin and profile. Use the same lookup for settings, probes, planning, speech and benchmarks. Keep built-in vendor accounts at their official origins. | Origin, port and profile tests. Users must save custom server keys again because older accounts do not identify a destination safely. |
| SW-03 | List screenshot-capable fallback destinations. | Synthetic profile test. |
| SW-04–07 | Parse content and usage separately and reject unsuccessful completion reasons before emitting same-packet text. | Parsed packets and combined loopback stream. |
| SW-08–11 | Use the same enabled check for ID and label resolution. Include PID in approval identity. Reject Boolean points and prefer exact values to partial labels. | Disabled click, changed PID, Boolean point and York fixtures. |
| SW-12–14 | Parse explicit years and round-trip calendar components, searching for valid leap dates. | Named years, ISO rejection and leap-day probes. |
| SW-15 | Suppress pictures on invalid secure regions or rendering failure. | Retina masking test. Allocation failure needs fault injection. |
| SW-16–20 | Check live focus, PID and protection after aiming. Select only the requested range, insert multiline text directly and require readable matching contents. | Inspect native and browser fields with real Accessibility permissions. Unsupported fields may refuse insertion. |
| SW-21–24 | Check window title, geometry, process and available document URL. Namespace OCR results by window context. Pass snapshots explicitly and suppress images and OCR after incomplete traversal. | Validate real switching, protected fields and slow AX trees on-device. Identically titled documents without exposed identifiers can remain indistinguishable. |
| SW-25 | Compare the requested URL with the page and surface timeout as failure. | Redirects can yield conservative failures. Check real browsers. |
| SW-26–28 | Compensate interrupted chords, clicks and drag events. Require a takeover tap and bind each run loop to its tap. | Input and gate tests. Check OS-level event injection and permission revocation separately. |
| SW-29–31 | Bound server audio, commit short segments, preserve accumulated text and serialize mute state. | Loopback 66-second sample checks segment lengths and total bytes. Check recognition at segment boundaries with live speech. |
| SW-32–33 | Refresh installed names on workspace changes and lookup misses. Suppress ambiguous paths. | Temporary application folders test. |
| SW-34–36 | Invalidate probes on credential, effort and vision changes. Refresh model prices. Require click and scroll and time stream cancellation. | Model changes and loopback probes, including click-only rejection. Remote billing after cancellation cannot be inferred from local termination. |
| SW-37–38 | Resolve annotation frames off the UI thread with one tracking pass at a time. Clamp panel dimensions and origin. | Oversized display test. Check external monitor transitions visually. |
| SW-39–43 | Reuse cached names, skip idle listener ticks, share an OCR frame by snapshot, limit concurrent captures, cancel on timeout, bucket screen ranking, avoid extra window polling and sleep only for remaining wait time. | Timing probe, capture timeout and full suite. OS cancellation is cooperative. No claim of a fixed latency improvement. |
| SW-44–45 | Bound all history writes. Bind consent to visible controls, dialog, values and process. Re-resolve against the approved observation. | Dialog and PID fixtures and approval tests. No real transaction performed. |
| SW-46–50 | Apply scope checks to the first app too. Review repeated shortcuts and ambiguous claims without executing review output. Track failed steps separately from successful mutations. | Scripted planner regressions, guidance and multi-app tests. Intent and evidence review remain probabilistic and can add a provider call. |
| SW-51–52 | Reset usage at session start after previous billing. Bound numeric conversions before integer operations. | Metered sessions and extreme input tests. |
| SW-53–54 | Bind final recognition to voiced commits, ordered acknowledgments and turn generation. Keep the stricter timing check for approval. | Loopback delayed final and cut-before-ack tests. |
| SW-55–58 | Clear failed voice work, end sessions when profiles change, guard callbacks by session identity and retain mute on restart failure. | Missing-key and simulated device failure tests. Check device switches and live profile editing separately. |
| SW-59–60 | Track opening sockets, reject late publication and buffer early live audio with turn boundaries. | Closed speech and preconnection audio tests plus provider reconnection tests. |
| SW-61–63 | Report failed key removal, bind microphone test callbacks to their originating device and bound retired transcription IDs. | Inspect Keychain failure UI, leaving setup during tests and long sessions on-device. |
