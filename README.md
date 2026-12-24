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
.package(url: "https://github.com/coswic-ai/aipay-swift.git", from: "0.4.0"),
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

For models with `aipay.image_generation.maximum_image_bytes` above 4 MiB, confirm that version 0.3.0 or later is available and installed before calling `images.generate`. A single image can use the entire 12 MiB decoded limit. A shorter response bills only delivered images. Save both request keys before retrying a lost response.

If an older SDK fails to display a generated image because it exceeds 4 MiB, AI Pay has already charged for and saved the image. Upgrade and resend the same request with the original Idempotency-Key and Replay-Key to retrieve it without another charge.

Use your signed-in `client` and run only the call you need after confirming the cost.

Choose exact IDs from `GET /v1/models` with `aipay.availability.status` set to `available`. In order the examples need chat (`operation` is `chat` or absent), `audio_transcription`, `embeddings` and `image_generation`. Disable the action if no matching model is available. Chat, transcription and images require `ai.chat.create wallet.charge`. Embeddings require separate consent for `ai.embeddings.create wallet.charge`.

Read `aipay.capabilities.reasoning` first. The `supported_efforts` list shows native levels. On a reasoning model, another positive level can be mapped to a supported setting. You can also set the effort with `reasoning_effort`. When `mandatory: true` you cannot turn reasoning off. A missing or `null` value means unknown. Only show the off switch if `can_disable: true` and send just `reasoning: {enabled: false}` to disable it. `include_reasoning: false` or `reasoning.exclude: true` hides the reasoning. Reasoning tokens can still cost money. Choose a cache lifetime from `aipay.capabilities.prompt_cache.cache_control_ttls`. Omitting the lifetime requires `5m`. TypeScript and Python take `cache_control` on a content part. Swift uses `.cached(.text("Hello"), ttl: "5m")` and Kotlin uses `ChatContentPart.Cached(ChatContentPart.Text("Hello"), "5m")`.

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
- On `full_input_reserve` the SDK returns the original error immediately. Wait for pending calls to complete, reduce the input or raise the limit.
- If another chat request exceeds the spending limit, the SDK reads `maxAffordableOutputTokens` from the 422 error. A positive quote can trigger one smaller request with fresh keys. A zero quote stops the retry. With older servers that omit the token quote, the SDK uses the output price and the affordable amount.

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

Live audio and webhooks.

### Contextual embedding queries

Check `aipay.embedding.maximum_input_bytes` and `aipay.embedding.input_types` in the model list.
Use the same model and vector dimensions for indexing and searching. Send one string. When the model
lists `query`, use `document` for indexing (the default) and `query` for searches. Omit the option on
other models. Some models automatically truncate long strings. Split long documents to preserve all
the text. Shorten a rejected input and use a new request key after changing it.

```swift
let vector = try await client.embeddings.create(model: model, input: "May weather", inputType: "query")
```

### Upload retries

Keep the original request keys and exactly the same content. For 429, wait for Retry-After. For 409 in_flight, wait until the first upload is no longer running before checking the same keys. A new key can start a second paid call. Do not automatically retry an unknown outcome.


### Ask about an MP4

Use a chat model with video in aipay.capabilities.inputs and aipay.video_input in the live
catalog. Use its ID and the MP4 bytes encoded as standard base64. Send at most one
5 MiB clip in an 8 MiB JSON request. When meter is prompt_tokens, the preauthorization
uses text, PDF page count and decoded text, and clip duration to estimate the input, up
to `max_input_tokens_reserved`. The output hold is added separately. AI Pay uses the larger of the page estimate and the decoded text size for a PDF. It first reserves twice the measured tokens per page or second. If the balance or spending limit is too low, it tries the measured token count once unless a full hold is required. The text allowance stays in place. A missing page count or duration requires the full input allowance.
Check aipay.capabilities.sampling_parameters for each model before setting seed or another sampling field. A new route may accept attachments and drop a sampling field. Omit fields that are missing from the list.
Dedicated models use
`input_tokens_reserved`. The charge for measured usage cannot exceed the hold. A full hold can apply if the gaps between the full and estimated holds on your
pending, unresolved or input-capped requests in the last 24 hours are nonzero and
would exceed US$10 with this request. It also applies if three distinct users on
this route reached the charge cap for extra input of that kind in 24 hours. Extra
output alone does not affect later holds.
For PDFs check native_pdf_input.maximum_files. For WAV or MP3 check audio_input.

```swift
var videoParams = ChatParams(model: videoID, messages: [
  .user([.text("What happens first?"), .videoURL("data:video/mp4;base64," + mp4Base64)])
])
videoParams.maxTokens = 128
let clip = try await client.chat.completions.create(videoParams)
```

## Native web search and usage details (0.3.0)

Select an available model with `aipay.capabilities.web_search` in `GET /v1/models`.
Read `per_search_retail_usd` for the price of each search. Enable only on request.
The existing chat grant works. The default is one use, up to `max_uses_limit`.
The model can skip searching. Results count as input. The hold includes the
search budget and each round of input and output. Actual charges cannot exceed it.

```swift
var params = ChatParams(model: searchID, messages: [
  .user("Find the latest Python release. Cite python.org.")
], maxTokens: 512)
params.webSearch = WebSearchOptions(maxUses: 1)
let result = try await client.chat.completions.create(params)
let sources = result.choices.first?.message.annotations ?? []
let hits = result.usage.cachedTokens
```

Read URL citations from the assistant message or an `annotations` stream event.
To reuse streamed citations, append the entries from each `ChatStreamEvent.annotations` event to `annotations` in arrival order without changes. You can also omit them.
Treat URLs and text as untrusted. Update exhaustive stream switches for the new event.
The legacy web plugin and `:online` suffix are alternatives to the search tool.
Check the receipt for actual charges. The response and final stream receipt can
include `created` (Unix seconds), `usage.prompt_tokens_details.cached_tokens`,
`usage.prompt_tokens_details.cache_write_tokens`, `usage.completion_tokens_details.reasoning_tokens`
and `usage.server_tool_use_details.web_search_requests`. Missing readings are unknown.
Older responses and replays may omit them. Never add the details to totals again.
Use `usage.created` on receipt events and `usage.cachedTokens`, `usage.cacheWriteTokens`, `usage.reasoningTokens` and `usage.webSearchRequests` on both paths.

## Optional controls and long text

Set `verbosity` to `low`, `medium` or `high` when the model lists `aipay.capabilities.verbosity` as true.
Use `params.provider = ProviderOptions(requireParameters: true)` to require supported options.
Otherwise check `ignoredParameters` on the receipt, including the final stream receipt and replay.
Compatibility fields such as `metadata`, `store`, `user`, `sessionId`,
`trace` and `prediction` do not reach the model. Do not send secrets in those fields.

For plain text, read `textContextTokens` from the model listing when present.
Leave room for tools and the answer. Use streaming for long prompts. A prompt rejected before execution with
`context_length_exceeded` releases the hold. Shorten the prompt and use fresh request keys.
When you leave the output limit unset, the gateway may reduce it to fit the budget.
Look for `appliedMaxOutputTokens` on the receipt.

## Continue a conversation

Use `developer` for app instructions. Give speakers a `name` on any role except `tool`.
Let `answer` be the previous assistant message for “Name a season.” On the next turn,
reusing that message also sends its `refusal` if present. The example requests a concise summary.

```swift
var params = ChatParams(model: model, messages: [
  .developer("Answer briefly.", name: "Guide"),
  .user("Name a season."),
  .assistant(replyingWith: answer),
  ChatMessage(role: .user, content: .text("Another?"), name: "Bo")
])
params.reasoning = .init(summary: "concise")
let next = try await client.chat.completions.create(params)
```

A name and a refusal count toward input. You may omit prior `annotations` or
send them back unchanged. They stay out of the prompt and cost nothing. The receipt
lists `messages.annotations` for unrecognized entries. Keep citation history within
512 KiB per request. Use the original array when retrying with the same keys.

`reasoning.summary` accepts `auto`, `concise` or `detailed`. The model can omit the
summary. Unsupported requests follow the optional control rules above. A summary alone keeps the usual default effort.

## Prompt length pricing

Check `model.pricing.inputPriceTiers` in the model list. Use the last tier for which the total
prompt token count **exceeds** `tier.afterPromptTokens`. Equality keeps the previous
rates. Cache reads and writes already count toward the total. If no tier
applies, use the base prices. Otherwise `tier.retailPricesPerMillionUUsd` applies to the full
request, including output. Prices are strings in micro-USD per million units.

The hold uses an estimate. Check `receipt.priceTierAfterPromptTokens` for the threshold used at settlement.
Zero means base rates on a tiered model. A flat-price receipt omits the field.
A tiered request needs a server token quote for an automatic smaller retry.

## License

MIT — see `LICENSE`.
