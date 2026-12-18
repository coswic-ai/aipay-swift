# Changelog

## 0.1.0

First release of the AI Pay Swift SDK (iOS 15+, macOS 12+; no dependencies).

- Sign in with AI Pay: `AIPaySession` with `AIPayWebAuthenticator` (`ASWebAuthenticationSession`, PKCE S256, state check); https callbacks (iOS 17.4+ / macOS 14.4+) and reverse-domain custom schemes; tokens in the Keychain (`KeychainTokenStore`), renewed before expiry and once after a 401, single-flight because refresh tokens rotate; `signOut` revokes. Step-by-step functions on `AIPayConnect`.
- Chat: `client.chat.completions.create` and `stream` (an `AsyncSequence` of events; the receipt event is the financial final state, `StreamTruncatedError` when a stream ends without it). Idempotency-Key on every request, opt-in Replay-Key, automatic retries only where the TypeScript SDK retries, 422 budget shrink with new keys.
- `client.models.list()` (public catalog, cached at most 30 seconds and never past `valid_until`).
- Errors and receipt fields named as in the TypeScript SDK (`AIPayApiError` and its subclasses, `requestKeysOf`, `costUUsd`, …).
