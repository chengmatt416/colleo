# Colleo hosted server: design for discussion (22 Dec 2026, nothing built)

## Joining
1. Sign in with Google. The account is created now, marked "waiting for payment".
2. Set up an authenticator app (6-digit codes). It cannot be skipped. Ten recovery codes are shown once.
3. Pay on Polar. The checkout carries our account id, so a payment always finds its account.
4. The account becomes active from Polar's signed message, and also from a direct check when the person returns, so one lost message never locks out a paid user.
5. Mac: "Use Colleo's server", sign in with the same account. Phone: sign in, scan the code on the Mac.
Unpaid accounts are removed after 30 days, but never if Polar knows any order for them.
Ended payment: 7 days of grace, then read-only for 30 days, then deletion with an email before it.

## Encryption
- Mac and phone make their own keys. Private keys never leave the device.
- The QR code holds a one-time secret the server never sees. A typed code works too; both screens then show the same three words to compare.
- Chat, pictures, files, screen, control, voice and notification text are encrypted on the device (X25519, HKDF, AES-256-GCM).
- The server can still see: email, payment state, device count, times, sizes and network addresses.
- Lost all devices: pair again. We cannot recover old messages.

## Trust
- Server code is public, built by GitHub, and each release lists its hashes with a build attestation.
- The Mac downloads the phone page now and then and compares it with the signed release list; a mismatch warns and stops sending.
- Limit: a web page is delivered by the server, so a hijacked server could give one person a changed page. The Mac check finds a page changed for everybody, not one aimed at a single phone. A native phone app would close this.
- Extra protection: approving a new device always needs the Mac.

## Cost limits
- Each account's room counts its own use and stops at a budget of $1.50 a month.
- Suggested allowance: 5 GB of files, 200 hours of live screen, 95 MB a file. At the limit live view pauses; chat and decisions keep working from a reserve.
- An account-wide counter refuses live view before total cost can pass the money received that month.
- Cloudflare's own spending limits are the last safety net only; Cloudflare says they are not exact.
