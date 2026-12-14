# ForceLandscape
Fork of ForceDuoApp (GPL-3.0) for **iPad**: force apps that only support portrait to run in **landscape**.

> [!NOTE]
> This fork keeps the original architecture (CoreServicesStore parsing, hotd0g/worse_query sandbox escape, respring flow) but changes the patching target: instead of rewriting the cached SDK version in LaunchServices' store, it patches each selected app's own `Info.plist` inside its bundle container. See [Design](#design) for why.

# Install
Build the unsigned IPA (see [Build](#build)) and sign it with Sideloadly, AltStore, SideStore or any other tool.

# Design
- **What is patched.** On iPad, SpringBoard reads `UISupportedInterfaceOrientations~ipad` and `UIRequiresFullScreen` from the app's `Info.plist` at runtime; the CoreServicesStore record does **not** cache orientation metadata, so there is nothing orientation-related to patch in the store. ForceLandscape therefore adds `UIInterfaceOrientationLandscapeLeft/Right` to `UISupportedInterfaceOrientations~ipad` and clears `UIRequiresFullScreen` in the app's live `Info.plist`, with a per-app toggle. The untouched plist is backed up inside the app's own storage before the first change and restored when the app is switched off.
- **App discovery** still comes from the CoreServicesStore parser (`FDEngine.m`), which maps bundle ID → bundle container UUID → bundle path. Only the store *reader* is reused; the store is never written.
- **Access.** App bundles live in `/private/var/containers/Bundle/Application/…`, which hotd0g cannot reach, so patching needs the **worse_query** grant. worse_query is patched from **iOS 27.3 beta 2**, so the Info.plist patch works on **iOS 15.0 – 27.3 beta 1**. On newer builds the app list still loads (via hotd0g) but patching reports that the container is unreachable.
- **Re-sign warning.** `Info.plist` is covered by the code signature (CodeDirectory special slot and the sealed-resources hash), so patching always invalidates the signature and the app **will not launch until re-signed**. The app detects this (`SecStaticCodeCheckValidity`), shows a "Needs re-sign" badge, and offers a per-app **Re-sign** button. Re-signing uses a certificate (`.p12` + password) and provisioning profile you add in Settings / the dock's Certificate button; it produces a *valid* signature with your identity. ForceLandscape does **not** bypass or weaken signature verification. Use only a certificate you are authorized to use. On iOS builds where the on-device signer API is unavailable, re-sign externally with Sideloadly/AltStore.
- **Safety.** Apple system apps are never listed for patching; every write is preceded by a backup, written atomically and verified by reading back; the respring flow is unchanged.

# Build
```sh
cd ForceDuoApp
xcodegen generate        # regenerates ForceLandscape.xcodeproj from project.yml
# open ForceLandscape.xcodeproj in Xcode, set your team, build an unsigned IPA
```
Deployment target iOS 26.0+ (Liquid Glass UI). The original app targets iOS 15.0–27.3 RC for the store-escape parts; this fork additionally requires worse_query (≤ 27.3 beta 1) for patching.

# Risks
- Patching a third-party app's bundle modifies software you do not own; some apps may misbehave in landscape. Toggle the app off to restore its original `Info.plist` (a re-sign is needed again).
- Re-signing with a certificate changes the app's identity/entitlements depending on the profile; keep backups of the original signature if that matters to you.
- Store layouts and sandbox-escape bugs change between iOS builds; the layout discovery is validated against the app's own record before use, and patching fails closed (nothing is written) when anything does not verify.

# Credit
- ForceDuoApp by 34306 (GPL-3.0) — original project this fork is based on
- hotd0g by Simon Münch (lostfnm), GPL-3.0: sandbox escape through siriactionsd + PhotosFileProvider (iOS 15.0 – 27.3 RC)
- [worse_query](https://github.com/forcequitOS/worse_query) by Taj C (forcequit), GPL-3.0
- NeoSpring respring: neonmodder123, skadz108, rooootdev; GestaltX / Ketamine page (GPL-3.0)

# License
ForceLandscape includes hotd0g and worse_query, both GPL-3.0, so the whole app is released under the GPL-3.0 (see `LICENSE`). All original credits above are preserved.
