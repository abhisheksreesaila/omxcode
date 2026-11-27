# GOAL 86 (draft): mojoui.passkey, sign in with a passkey on iPhone, Mac and Android

**Why:** goal 84's apps run on phones, but a live account needs a sign-in the phone can do itself. Soak Mission's server
already speaks WebAuthn (`/register/*`, `/login/*`); its phone app had to be handed a cookie. Base: goal 84. Status: draft.

## Shape
`mojoui.passkey`: `Passkey.register(msg, options_json)` and `Passkey.assert_(msg, options_json)` as system asks
(`SystemAsks`, like share); the answer is the WebAuthn JSON the server's verifier takes. The app posts it with `mojoui.http`.

## Milestones
| # | Milestone | Proof |
|---|---|---|
| M1 | iPhone/Mac: `ASAuthorizationController` with `ASAuthorizationPlatformPublicKeyCredentialProvider` from Mojo (a delegate class made once; presentation anchor = the host's window) | needs an associated-domains entitlement on a real App ID (a paid Apple developer account): the owner's step, written as a `wizard`; until then BLOCKED with that one line |
| M2 | Android: Credential Manager (`androidx.credentials`) through JNI | the emulator with a Google account and a screen lock: register then sign in against a local WebAuthn server (`py_webauthn`) |
| M3 | GTK and the web: the web host passes the page's own `navigator.credentials`; GTK opens the system browser (RFC 8252, `mojoui.signin`'s loopback) | headless Chromium's virtual authenticator (CDP `WebAuthn.addVirtualAuthenticator`) |
| M4 | phonecheck signs in to a local test server and shows "signed in" | `scripts/check 86`, reviewer PASS |

Risks: entitlements can't be faked by a Linux-signed build (xtool signs with the owner's Apple ID: associated domains need
a paid team); the relying-party ID must be a domain the app proves it owns (an `apple-app-site-association` file).
