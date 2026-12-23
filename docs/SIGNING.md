# Permissions, keys and updates

macOS remembers two things by an app's code signature: the permissions it was given, and the Keychain entries it made. An app whose signature changes with every version loses both. SpaceWalk 0.1.4 and older did. This is how 0.1.5 and later avoid it.

## Permissions

- **One identity.** Every build is signed with the same certificate, so macOS sees an update as the same app. If you build SpaceWalk yourself, `scripts/setup_signing.sh` makes such a certificate for you, once.
- **Repair.** If the signature does change (you move from someone else's build to your own, or from 0.1.4), System Settings still shows SpaceWalk switched on, but the entry no longer counts. When you click **Allow…** in Setup, SpaceWalk removes its own dead entry first (`tccutil reset <permission> app.spacewalk.mac`), once per signature, and then asks again. It never touches another app's entry.
- **Place.** Opened from the disk image, SpaceWalk asks to be moved to Applications.

macOS always asks a person to allow Accessibility, Screen Recording and the microphone the first time. No app can skip that.

## Keys

The Keychain locks an entry to the exact program that made it, even when the certificate stays the same. An updated app would have to ask for the Mac password.

So the keys belong to a small service inside the app, `SpaceWalkKeys.xpc`. Its source is `KeyHolder/main.c`. It is the same, byte for byte, in every version. With each key it stores the signing requirement of the app that saved it, and gives the key only to a caller that meets it; the caller is identified by the message, not by a process number. A differently signed copy gets nothing and has to be given the key again. It never opens a password window.

- **Do not rebuild or re-sign the key holder for a release.** `build_app.sh` copies it as it is. If it changes, everyone has to enter their keys again.
- To check that the copy in this repository comes from the source, run `scripts/build_keyholder.sh /tmp/check` and compare. The same compiler gives the same bytes (Apple clang from Command Line Tools for macOS 27); another version may not.
- Keys saved by 0.1.4 or older are locked to that build. Settings offers to bring one over, for which macOS asks for the password once, or you paste the key again.

## Sharing builds

Whoever publishes releases must sign them all with the same certificate and keep it. If it is lost, everyone has to allow the permissions and enter their keys once more.

A self-signed certificate keeps permissions, but Gatekeeper does not know it: people have to choose **Open Anyway** in System Settings › Privacy & Security after downloading. Only an Apple Developer ID and notarization remove that warning. Set `SIGN_IDENTITY` to the Developer ID and use it from then on; that change of identity costs everyone one more round. Notarization also wants the key holder signed with the Developer ID, so do it in the same release.

`UNIVERSAL=1 scripts/build_app.sh` makes a download for Apple silicon and Intel.
