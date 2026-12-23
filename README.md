# AI Pay Swift SDK (iOS, macOS)

> **Open sign-up.** Anyone can open an AI Pay account with a Coswic account; no invitation is needed, and the same goes for your users the first time they use your app's "Sign in with AI Pay". New accounts have no free credit; top up and you can use AI. Create your app in the Console, then integrate with its public client ID and the flow below.

Sign users in with AI Pay and call models from an iOS or macOS app; each response carries its receipt (what the user was charged). The package has no dependencies.

- iOS 15+, macOS 12+ (visionOS works too); Swift 6 toolchain (Xcode 16 or later).
- An https callback (`https://yourapp.com/…`) needs iOS 17.4 / macOS 14.4 or later; a reverse-domain custom scheme works on every supported version.
- **Developer guide**: https://ai-pay.coswic.ai/docs?lang=en — scopes, request rules, receipts, retry discipline, error codes.
- **Models and prices**: https://ai-pay.coswic.ai/models?lang=en (JSON at `GET /v1/models`). Use the exact model `id` from the catalog.

The examples use placeholder hosts (`https://api.aipay.example`, `https://auth.aipay.example`); use the API base and authorization server of the environment you integrate with — the developer guide fetched from that environment has both filled in.

## Install

Swift Package Manager, in Xcode (File → Add Package Dependencies) or in `Package.swift`:

```swift
.package(url: "https://github.com/coswic-ai/aipay-swift.git", from: "0.2.0"),
// target dependency:
.product(name: "AIPay", package: "aipay-swift"),
```

## 1. Register the redirect URI

In the AI Pay Console, add your app's redirect URI. It must match character for character:

| Callback | Example | Needs |
|---|---|---|
| https callback (preferred) | `https://yourapp.com/auth/aipay` | iOS 17.4+ / macOS 14.4+, the Associated Domains entitlement `webcredentials:yourapp.com`, and your app listed under `webcredentials` in `https://yourapp.com/.well-known/apple-app-site-association` (`ASWebAuthenticationSession` checks this service type, not `applinks`) |
| Custom scheme | `com.yourapp.ios:/oauth/callback` | The scheme is a domain you control written in reverse: all lowercase, at least two parts, then `:/` and a path. `myapp://` is not accepted. |

With a custom scheme, any app on the device could claim the same scheme, so AI Pay always asks the user to confirm on the consent screen, even when they connected before (RFC 8252 §8.6); the PKCE verifier that only your app holds keeps a stolen code useless. An https callback is verified by the system against your domain and has neither issue.

`ASWebAuthenticationSession` receives the callback itself: you do not register the custom scheme in `Info.plist`, and the https callback does not go through your app delegate. Developers report the https callback failing in the Simulator while it works on a device; test it on a device.

## 2. Sign in

```swift
import AIPay

let config = ConnectConfig(
  authOrigin: URL(string: "https://auth.aipay.example")!,
  clientId: "<your app's client_id>",
  redirectURI: "com.yourapp.ios:/oauth/callback")

// One session per app: it keeps the tokens in the Keychain and renews them.
let session = AIPaySession(config: config)

if !(await session.isSignedIn) {
  try await session.signIn(using: AIPayWebAuthenticator())
}
let me = try await session.userInfo()  // me.sub: the user's stable id for your app
```

`signIn` opens the system sign-in window (`ASWebAuthenticationSession`, never an embedded web view), checks `state`, exchanges the code with PKCE (S256) and saves the tokens. The default scopes are `openid email ai.chat.create wallet.charge offline_access`:

- `offline_access` gives a refresh token (30 days, rotating) so the user stays signed in; the access token lasts 15 minutes and the session renews it a minute before it expires and once after a 401. Renewals are single-flight, because each one invalidates the previous refresh token.
- Leave `offline_access` out of `scopes` to have the user authorize again whenever the access token expires. A sign-in-only app asks for `["openid", "email"]`.

The tokens are stored as one Keychain item (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`: readable after the first unlock, never in backups or on another device). Use one session in one process: two processes renewing the same refresh token at once end the session (pass a `KeychainTokenStore` with an `accessGroup` only if a single process at a time uses it). `session.signOut()` forgets the tokens on this device and revokes them at AI Pay (best effort): the refresh token stops working at once, while an access token already issued can still call the API until it expires (at most 15 minutes). A sign-out while a sign-in is completing wins: that sign-in throws `ConnectError.signInRequired` and its tokens are revoked. The code exchange and the save finish even if the calling task is cancelled meanwhile (the code is single use).

On macOS the item goes to the data protection keychain, which needs a signed app with a team ID; an unsigned build (for example `swift run`) gets `errSecMissingEntitlement` (-34018). There, pass `KeychainTokenStore(account: clientId, useDataProtectionKeychain: false)` to use the login keychain instead.

Errors: `ConnectError` with `kind`:

| `kind` | Meaning |
|---|---|
| `.cancelled` | The user closed the sign-in window. |
| `.authorizationFailed` | AI Pay returned an error; `oauthError == "access_denied"` when the user declined. |
| `.signInRequired` | Nothing to renew with (never signed in, signed out, the access token expired without a refresh token, or the token endpoint refused the refresh token with `invalid_grant` or `token_inactive`: expired, revoked, or already used). Sign in again. When it ends a chat request, `requestKeys` holds that request's keys: after signing in, resend the same payload with them. |
| `.configuration` | The configuration cannot work; `message` says what to change (for example an unregistrable redirect URI). |
| others | `stateMismatch`, `missingFlowState`, `missingCode`, `redirectMismatch` (restart the sign-in); `tokenEndpoint`, `userInfoEndpoint`, `revocationEndpoint`, `invalidResponse` (`status`, `body`). |

A network failure is an `AIPayTransportError`. It and any other token endpoint error (`.tokenEndpoint`, for example `invalid_client` while AI Pay is having trouble) keep the tokens: the access token in use still serves until it expires, and the next call tries again.

Driving the browser yourself: `let url = try await session.beginSignIn()`, open it, then `try await session.completeSignIn(callbackURL:)` with the URL your app received. The step-by-step functions are on `AIPayConnect` (`createConnectURL`, `handleCallback`, `exchangeCode`, `refreshAccessToken`, `getUserInfo`, `revokeToken`).

## 3. Call models (the bill travels with the response)

```swift
let client = AIPayClient(baseURL: URL(string: "https://api.aipay.example")!, session: session)

let models = try await client.models.list()  // public catalog, cached up to 30 seconds
let model = models.first { $0.isChat && $0.isAvailable }!.id

let reply = try await client.chat.completions.create(
  ChatParams(model: model, messages: [.user("Hello")], maxTokens: 256))
print(reply.choices.first?.message.content ?? "")
print(reply.aipay.totalChargedUUsd ?? reply.aipay.costUUsd ?? "")  // µUSD, as a string of digits
```

Streaming:

```swift
let stream = try await client.chat.completions.stream(ChatParams(model: model, messages: [.user("Hello")]))
for try await event in stream {
  switch event {
  case .delta(let text, _): print(text, terminator: "")
  case .receipt(_, let aipay, let finishReason): print("\ncharged:", aipay.costUUsd ?? "", finishReason ?? "")
  case .replay(let completion): print(completion.choices.first?.message.content ?? "")
  default: break  // reasoning, audio, toolCalls, refusal, logprobs
  }
}
```

- The financial final state of a stream is its `receipt` event. A stream that ends, fails or is cancelled before it throws `StreamTruncatedError`: the outcome is unknown and the request may have been charged. Resend the same `ChatParams` with `idempotencyKey`/`replayKey` set from `error.requestKeys` to learn the result; never start over with new keys.
- After the receipt the charge is booked; a disconnect then is harmless.
- `ChatParams` also takes images, audio and files (`ChatContentPart`), tools (`ChatTool`, `ChatToolChoice`), structured output (`ChatResponseFormat`), logprobs, `modalities` and `audio`. Send only what the model's `capabilities` declare.

### Reasoning and media requests (0.2.0)

Use your signed-in `client` and run only the call you need after confirming the cost.

Choose exact IDs from `GET /v1/models` with `aipay.availability.status` set to `available`. In order the examples need chat (`operation` is `chat` or absent), `audio_transcription`, `embeddings` and `image_generation`. Disable the action if no matching model is available. Chat, transcription and images require `ai.chat.create wallet.charge`. Embeddings require separate consent for `ai.embeddings.create wallet.charge`.

Read `aipay.capabilities.reasoning` first. Use `low` only if it appears in `supported_efforts`. You can also set the effort with `reasoning_effort`. When `mandatory: true` you cannot turn reasoning off. A missing or `null` value means unknown. Only show the off switch if `can_disable: true` and send just `reasoning: {enabled: false}` to disable it. `include_reasoning: false` or `reasoning.exclude: true` hides the reasoning. Reasoning tokens can still cost money. Choose a cache lifetime from `aipay.capabilities.prompt_cache.cache_control_ttls`. Omitting the lifetime requires `5m`. TypeScript and Python take `cache_control` on a content part. Swift uses `.cached(.text("Hello"), ttl: "5m")` and Kotlin uses `ChatContentPart.Cached(ChatContentPart.Text("Hello"), "5m")`.

`max_completion_tokens` is an alias for `max_tokens`. If you send both, give them the same value.
Chat accepts `n` of 1 only. `usage` and `stream_options` are compatibility options and cannot suppress a receipt.
Use `maxCompletionTokens`, `maxTokens`, `streamOptions`, `reasoningEffort` and `includeReasoning` for the corresponding request fields. `ChatParams` also accepts `n`, `usage` and `reasoning`.

```swift
var params = ChatParams(model: chatID, messages: [.user("Hello")])
params.reasoning = .init(effort: "low")
params.includeReasoning = false
let answer = try await client.chat.completions.create(params)
let transcript = try await client.audio.transcriptions.create(
  model: speechID, inputAudio: .init(bytes: recording, format: "wav"), language: "zh")
let vector = try await client.embeddings.create(model: vectorID, input: "Hello")
let picture = try await client.images.generate(model: imageID, prompt: "A blue boat")
```

For transcription choose a model that accepts WAV. Use standard base64 without a URL prefix for TypeScript and Python, `Data` for Swift or `ByteArray` for Kotlin. Read `text` for the transcript. An empty string means silence. A receipt-only replay omits the transcript. Without a Replay-Key, a lost reply can leave you with a charge and no way to retrieve the transcript. Transcription, embedding and image calls have no automatic retries. Securely preserve the original payload, request keys and `aipay.request_id`. Check the original request if the outcome is unknown.

Media calls send one POST. On a 401 they return the error without automatically renewing the token or resending the request. Before a media call, generate and securely save your own `idempotencyKey` and `replayKey` with the original payload. A timeout or cancellation can occur after charging, before the SDK can give you the generated keys. Check the original outcome before sending anything else.

## 4. Request keys and retries

- Every chat request gets an `Idempotency-Key` (UUID). Every error it can end with keeps the pair: `requestKeysOf(error)`. A same-key resend of a settled request returns its receipt and charges nothing again. Until the request is settled (a moment after its response; longer after an unknown outcome, while AI Pay confirms the cost upstream) the resend answers `IdempotencyConflictError` with `reason == "in_flight"`: wait and send it again. **A same-key POST is not read-only**: if the original never arrived, it can run now.
- The `Replay-Key` is opt-in: `AIPayClient.Options(autoReplayKey: true)` generates one per request, so a resend within 15 minutes returns the original content instead of the receipt alone.
- Automatic chat retries, with the same keys and exponential backoff that honors `Retry-After` (`maxRetries`, default 2): `ProviderError` with `retryable == true`, `RateLimitedError` (429) and requests that got no response. Never retried automatically: unknown outcomes (`outcomeUnknown`), error frames inside a stream, failures while reading a response body, price refusals (`pricing_stale`, `model_price_unavailable`) and cancellation.
- On a chat 401 the session renews the token once and the same request is sent again with the same keys (never with the token of a later sign-in). A 401 that reaches your code means the token could not be renewed: `ConnectError.signInRequired` means sign in again. An `AIPayApiError` with status 401 or another `ConnectError` keeps the session, so try again later: the API could not check the token for a moment, or there is no refresh token (the access token then serves until it expires). The exception: tokens with neither a refresh token nor a known expiry end the session at that 401 (`isSignedIn` turns false and the next call throws `.signInRequired`).
- Chat 422 `budget_exceeded`: `maxTokens` is shrunk from `max_affordable_uusd` and the request is sent once more with new keys (nothing ran on a 422). Turn it off with `shrinkOnBudgetExceeded: false`.

## 5. Errors

API errors are `AIPayApiError` (`status`, `code`, `message`, `requestId`, `details`, `retryable`, `reason`, `outcomeUnknown`, `charged`, `requestKeys`). Catch a subclass for one kind:

| Class | When |
|---|---|
| `InsufficientBalanceError` | 402: the user's AI balance is too low (`shortfallUUsd`). |
| `BudgetExceededError` | 422: over a limit the user set (`which`, `limitUUsd`, `maxAffordableUUsd`). |
| `AuthorizationError` | 403: the authorization is revoked, paused, or needs the user's consent again. |
| `IdempotencyConflictError` | 409 (`reason`: `payload_mismatch`, `in_flight`, `unknown_outcome`, `reclaimed_before_dispatch`). |
| `RateLimitedError` | 429. |
| `ProviderError` | Provider, accounting, catalog and capacity errors, including 500 `usage_unknown`. |

Below the API: `AIPayTransportError` (`phase` `.connection` = no response arrived, `.response` = the body could not be read) and `StreamTruncatedError`. Branch on `code`, never on `message`. The SDK logs nothing; tokens and the Replay-Key never appear in descriptions or `dump` output.

## Testing your app

Every network call goes through `AIPayHTTPTransport`; pass your own to `AIPayClient`, `AIPaySession` and `AIPayConnect` functions to test without a network. `InMemoryTokenStore` replaces the Keychain.

## Not included yet

Live audio, webhooks, web search.

## License

MIT — see `LICENSE`.
