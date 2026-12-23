# Changelog

## 0.2.0

- Send reasoning controls, explicit cache breakpoints, `max_completion_tokens`, `n`, `stream_options` and `usage`. Preserve the chosen token-limit spelling on a budget retry.
- Add `client.audio.transcriptions.create` with receipt recovery and no automatic retries.
- Add `client.embeddings.create` and `client.images.generate`. Read reasoning and prompt cache capabilities from the model list.
- Include the new cached content part in exhaustive switches over chat parts.

## 0.1.0

First release of the AI Pay Swift SDK (iOS 15+, macOS 12+; no dependencies).

- Sign in with AI Pay: `AIPaySession` with `AIPayWebAuthenticator` (`ASWebAuthenticationSession`, PKCE S256, state check); https callbacks (iOS 17.4+ / macOS 14.4+) and reverse-domain custom schemes; tokens in the Keychain (`KeychainTokenStore`), renewed before expiry and once after a 401, single-flight because refresh tokens rotate; `signOut` revokes. Step-by-step functions on `AIPayConnect`.
- Chat: `client.chat.completions.create` and `stream` (an `AsyncSequence` of events; the receipt event is the financial final state, `StreamTruncatedError` when a stream ends without it). Idempotency-Key on every request, opt-in Replay-Key, automatic retries only where the TypeScript SDK retries, 422 budget shrink with new keys.
- `client.models.list()` (public catalog, cached at most 30 seconds and never past `valid_until`).
- Errors and receipt fields named as in the TypeScript SDK (`AIPayApiError` and its subclasses, `requestKeysOf`, `costUUsd`, …).
