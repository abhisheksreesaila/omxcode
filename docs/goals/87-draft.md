# GOAL 87 (draft): mojoui.push and StoreKit 2, reaching a closed app and selling inside it

**Why:** a phone game's claims and alerts must reach a phone whose app is closed, and iOS requires in-app purchase for digital
goods. Base: goals 84 and 83 (`swiftbridge`: StoreKit 2 is Swift-only). Status: draft.

## Shape
`mojoui.push`: `App.wants_push() -> Bool`; the host registers and hands the token to `update()` as an Event; a notification
tapped opens the app with its payload as an Event. `mojoui.store`: `Store.products(msg, ids)`, `Store.buy(msg, id)`,
`Store.entitlements(msg)` as effects.

## Milestones
| # | Milestone | Proof |
|---|---|---|
| M1 | iPhone: `UNUserNotificationCenter` authorization + `registerForRemoteNotifications` from Mojo; the token as an Event | the Simulator accepts `xcrun simctl push <udid> <bundle> payload.apns`: the payload reaches `update()` (driven by `MOJOUI_TEST`); real APNs needs the owner's key (wizard) |
| M2 | Android: FCM through JNI (the token, a data message) | the emulator with Google Play services and a test Firebase project (owner's step) |
| M3 | StoreKit 2 through goal 83's Swift bridge: products, purchase, `Transaction.updates`, `currentEntitlements` | Xcode's StoreKit configuration file in the Simulator (local testing, no App Store Connect); a test purchase shows up as an entitlement |
| M4 | Google Play Billing through JNI | a license-test account on the emulator (owner's step) |
| M5 | phonecheck: a push tab and a "buy" tab | `scripts/check 87`, reviewer PASS |

Risks: everything past the Simulator needs the owner's accounts (APNs key, Firebase, App Store Connect, Play Console); the
server half (an APNs sender beside Web Push) is the app's, not the framework's.
