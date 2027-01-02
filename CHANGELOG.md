# Changelog

## 0.50.0

- Use `.grammar(rule)` or `.python` with `ChatResponseFormat`. Models may ignore or reject either option. Update exhaustive switches over `ChatResponseFormat` to cover both new cases. Replies stay text. Delivered answers are charged even when their format differs.
- Read a saved flex receipt using `billed` for the rate and `served` for the provider's report. A missing report stays null. This change does not enable new flex requests.

## 0.49.0

- Read optional Chat counters such as `inputAudioTokens`, `outputAudioTokens`, `outputImageTokens`, `inputVideoTokens`, `cacheWrite12hTokens`, `cacheWrite30mTokens`, `acceptedPredictionTokens`, `rejectedPredictionTokens`, `webFetchRequests`, `toolCallsRequested` and `toolCallsExecuted`. Existing calls are unchanged.

## 0.48.0

- Use `.inputVideo(url:)` for the legacy Chat video form. Include `.inputVideo` when switching over every content part. The current and legacy spellings both take a nested `video_url` object. Send an optional `model` on a previous assistant message without changing the route for the current request.

## 0.47.0

- Check `toolResultPdfEngines` and `defaultToolResultPdfEngine` before returning a Chat file or using `ResponsesParams.inputPdf` in a function or custom tool result.
- Keep the original call ID and history. Check the model’s PDF limits and page fees before sharing documents.

## 0.46.0

- Send screenshots in Chat tool results with `ChatMessage.tool`. In Responses use `ResponsesParams.functionToolResult` and `ResponsesParams.customToolResult` for text or image parts.
- Set `webSearchOptions` to `WebSearchContextOptions()` to start a paid search with medium context or keep the settings of an existing search. You can also select low, medium or high.
- Check tool result images and strict function declarations on the model. A false strict flag means the route has no declaration. AI Pay still forwards `strict`. Always validate arguments.

## 0.45.0

- Use `ResponsesParams.toolNamespace`, `additionalTools` and `customToolResult` to organize Responses tools, preserve raw text calls and return results.
- Select `reasoning.context` for Chat or Responses. Request Messages history edits and read optional counters on messages and final streaming events.

## 0.44.0

- `ModelCapabilities.audioOutput` describes the exact fee and the voice rule on a Chat model.
- Stream a fixed-price MP3 without voice options. The client reads large audio fragments without increasing the ordinary text limit.

## 0.43.0

- Pass `user`, `sessionId` and `trace` to `images.generate`, `audio.transcriptions.create`, `embeddings.create`, `createBatch`, `createGrouped` and `videos.create`, or set them on `VideoParams`. AI Pay keeps them out of provider requests.
- Use `size` on the short `videos.create` overload. Read `defaultDuration`, `defaultGenerateAudio` and `supportedSizes` on `VideoInfo`.
- Set `ResponsesParams.clientMetadata` (string values) and `MessagesParams.contextManagement` as local compatibility fields.
- Use `MessagesParams.webPlugin` to request web search on Messages. Pass `trace` and `user` as local compatibility fields.
- Call the new `videos.create` overload with just a model and prompt on eligible models. Read the selected settings on the job. Existing `VideoParams` calls are unchanged.
- Use this version or later with `stream: true` for image generation. The client returns a single result after the final event and preserves the request keys on malformed streams. No partial previews.
- Responses accepts web search plugins and ScaleDown field descriptions. Supply the prior assistant text when replaying an in-progress message.

## 0.42.0

- Check `exaInputs`, `exaPDFEngines`, `exaInlineOnly` and `exaTextOnly` before attaching files to an Exa search. See `web_search.exa.inputs`, `pdf_engines` and `inline_only`. Older listings support text only.

## 0.41.0

- Search within a path or pass an empty list. Check the model before combining both domain lists on Exa or using an approximate location with native search. See `webSearchSupportsLocation`, `WebSearchLocation` and `userLocation`.

## 0.40.0

- Read `messagesSystemForwarding`, `messagesSystemClearAt` and `messagesSystemEfforts`. Keep inline entries in the original Messages array.

## 0.39.0

- Check `supportsMixedMessagesCache` and read `cacheCreation1hInputTokens` and `cacheCreation5mInputTokens` from Messages usage. No initializer changes.

## 0.38.0

- Read `messagesClientToolTypes` and `messagesBashEngines`. Use `MessagesClientTools.bash()`, `.textEditor()` and `.decline(toolUseId:)` with Messages. For the dated shell declaration use `MessagesClientTools.bash20250124()`. The SDK never executes a command or opens a proposed path.

## 0.37.0

- Read `responsesApplyPatchEngines`, add `ServerTool.applyPatch()` to Responses and report a decision using `ResponsesParams.applyPatchResult(callId:completed:output:)`. Review `applyPatchCalls` and the receipt on the final response. These methods never open or edit files.

## 0.36.0

- Read `aipay.capabilities.long_decode` and pass the final marker with `continuationReceipt` on Chat, Messages and Responses. Continuation requests with a receipt preserve the cumulative output limit on a budget refusal.

## 0.35.0

- Check `model.originalImageLimits` and send `.imageURL(url, detail: .original)`.
- Use `ResponsesParams.allowedTools` to select functions and read `responsesAllowedToolModes` before sending.

## 0.34.0

- Defer selected functions with `deferLoading` on Chat, Messages and Responses. For a model that lists built-in tool search on its Messages or Responses endpoint, let the model select functions and read the aggregate counts alongside the last turn.

## 0.33.0

- Use `serviceTier` or `speed` for optional paid priority processing. See `ModelInfo.priority` and `AIPayReceipt.serviceTier` for prices and billing. Messages also supports `standard_only`.
- Existing calls can omit the new arguments. If you use an initializer as a function value, adding defaulted parameters can break its type. Keep the original overload or wrap the call in a closure.

## 0.32.0

- Breaking for exhaustive switches: handle the new `ChatContentPart.videoClip` case.
- Request `context-compression` and `response-healing` with Chat, Responses or Messages. Preserve explicit `transforms: []`. Read `aipay.context_compression` and `aipay.response_healing` on the receipt.

## 0.31.0

No separate release. Included in 0.32.0.

- Use `.videoClip` in Chat and `ResponsesParams.inputVideo` in Responses. Keep `.videoURL` for a plain URL.
- Check `aipay.video_input.youtube` and `sampling` before sending a public link. Read `aipay.video_seconds_limit` (`videoSecondsLimit`) for the time allowed when the service supplies an end.

## 0.30.0

No separate release. Included in 0.32.0.

- Expose the optional `cutReason` receipt field for a long JSON answer stopped by the service time or size limit.
- Check `requiredChatParameter` (`required_chat_parameter` over HTTP) before choosing a chat model. For field extraction, pass field names and descriptions in `ProviderOptions.scaledownEntities` (`provider.options.scaledown.entities`).
- Read `maximumCompletionSeconds` and `maximumHoldSeconds` on `BatchInfo` or `BatchJob` for the processing and wallet hold limits (`maximum_completion_seconds` and `maximum_hold_seconds` over HTTP).

## 0.29.0

No separate release. Included in 0.32.0.

- Read `quantityUnit` and `maxOutputTokensByDuration` from a video model to check the hold before submitting. Billed tokens on the receipt can be lower.

## 0.28.0

No separate release. Included in 0.32.0.

- Use `tokenLimits`, `alternateRate` and `recommendedSegmentSeconds` on `audioTranscription` to check the price and choose a segment length before uploading.

## 0.27.0

- Check `defaultLanguage` before transcribing audio. On models that default to English, specify the language for other recordings.
- Transcription results can include `inputTokens`, `outputTokens` and `totalTokens`. All three counts are optional. If any count is missing or the totals disagree, the transcript and duration remain available without the breakdown.
- The image editing guide shows how to round up each reference image separately when estimating megapixel charges.
- Use `timestampGranularities` for word or character timings, request SSE playback or supply dialogue turns on compatible speech models. Read `instructionMeter` before sending directions.
- When you request timestamps, the default is MP3 where supported and PCM on PCM-only routes. Complete audio can have empty timing lists. Keep the original request key to check the charge after an interruption.
- Use `keyterms`, `diarize` and `timestampGranularities` on compatible transcription models. Check `audioTranscription` for supported options.
- Read `imagePricing.lowerPriceApplied` for images where the provider billed less than the published price.
- Check `batchResolution` for the default size when generating or editing several images.

## 0.26.0

No separate release. Included in 0.27.0.

- Play speech with `client.audio.speech.stream`. Receive ordered audio blocks, the PCM rate and a final receipt. Receipt-only replays deliver no audio. Existing `create` still returns the complete file.
- Breaking for exhaustive switches. Handle the new `ChatStreamEvent.images` case.
- Request images in Chat with `modalities` and `imageConfig`. Read `message.images` and streamed image events and reuse assistant images on subsequent turns.
- Discover image replies and the separate Images price table on the same model via `chatImageOutput` and `imagePricing`.

## 0.25.0

No separate release. Included in 0.27.0.

- Read `tierPrices` for the retail price per output and any edit fee. Check `defaultQuality`, `defaultEditQuality` and limits before choosing a resolution.
- For image-only edits (`promptInput` is `omitted`), pass `inputReferences` without a prompt.

## 0.24.0

No separate release. Included in 0.27.0.

- Read `audioInputPricing` on the model and receipt for separate sound and cached sound prices. Check `audioInputItemized` before showing a breakdown.
- For a video request, `videoMaxPromptTokens` limits all inputs together when present.

## 0.23.0

- Use `size` for pixel dimensions on models that list `pixel_size`. Request a supported `quality` and choose JPEG or WebP to use compression where offered.
- Check `imageGeneration.pixelSize` and `imageGeneration.qualityFallback` before generation. Read `aipay.imagePricing` for automatic selections and billing details. Existing per-image requests still work.

## 0.22.0

- Send reference images through `inputReferences` with `images.generate`. Read resolution, format and reference limits from the model catalog. Support size, background, seed and strict handling of unsupported preferences.
- The SDK automatically generates both request keys for images. To supply your own recovery key, pass `replayKey` on the first request. Reuse the original payload and keys to retrieve encrypted images within 15 minutes of settlement. Omitting the size keeps the model’s default.

## 0.21.0

No separate release. Included in 0.22.0.

- Expose `ServerToolStop`, `serverToolStopConditions` and bounded web search. Send stops on Chat and Messages, and convert them with `ServerToolStop.list` for Responses.

## 0.20.0

No separate release. Included in 0.22.0.

- Add `ServerTool` and `ChatParams.serverTools`, Messages and Responses tool values, model capabilities and optional execution counts.

## 0.19.0

- Discover Messages search limits and build dated search tools with `MessagesWebSearch`. Read optional server tool counts and preserve search blocks and citations.

## 0.18.0

No separate release. Included in 0.19.0.

- Initialize Chat, Messages and Responses with `models:`. Add `MessagesFallback` and typed receipt attempts. Verify the actual model on streams and keep the original limits on list requests.

## 0.17.0

- Breaking for exhaustive switches: handle the new `ChatContentPart.storedFile` case.
- Add `uploadFile`, `listFiles`, `getFile`, `fileUsage`, `deleteFile`, `ModelInfo.fileIdInput` and `ChatContentPart.storedFile`. File storage requires a separate grant. Use a stored PDF even when its page count is unknown. The model reports the same input reserve policy as a direct attachment.

## 0.16.0

No separate release. Included in 0.17.0.

- Expose `mediaInputLimits` on `ModelInfo` for models that accept media. The object is optional on older servers. Check the attachment and complete JSON limits before submitting a paid request.

## 0.15.0

No separate release. Included in 0.17.0.

- Use `VideoFrameImage` for the opening and optional closing frame or `VideoReferenceImage` for reference images. Read `VideoInfo` for compatible inputs and prices.

## 0.14.0

- Pass public HTTPS image and PDF links on compatible Chat, Messages and Responses routes. Chat and Responses also accept supported video links. Read `aipay.https_input` for the route, hold and PDF options.
- Send a per-conversation `session_id`. HTTP clients can also use `X-Session-Id`. AI Pay forwards a scoped identifier. A session does not save history or guarantee cache savings.

## 0.13.0

> No separate release. These changes are included in the next published version.

- Select a PDF engine in Chat and Responses, read per-page OCR pricing and keep complete file annotations for Chat follow-ups. Distinguish files from URL citations on ordinary and streamed replies.
- Breaking for exhaustive switches: handle the new `ChatContentPart.promptCacheBreakpoint` case.
- Add request-level `cache_control` and `prompt_cache_options` for Chat, explicit text
  prefix markers and model capabilities for each control.

## 0.12.0

> No separate release. These changes are included in the next published version.

- Add `client.batches.create`, `retrieve` and `results` for deferred text requests, tiered receipts and paginated results.

## 0.11.0

- Add `client.videos.create`, `retrieve` and `download` for asynchronous video jobs, model-specific prices and verified MP4 downloads.

## 0.10.0

> No separate release. These changes are included in the next published version.

- Add `client.audio.speech.create` with model capabilities, binary audio, settlement receipt and explicit receipt-only replay.

## 0.9.0

- Select a separately priced `:tee` variant for Chat Completions, Messages or Responses, check its catalog flag and verify receipts against the variant. Zero retention remains independent.

## 0.8.0

> No separate release. These changes are included in the next published version.

- Send structured questions and value extractions with `client.decisions.create` and score documents with `client.rerank.create`. Inspect the model’s ranking limits and handle receipt-only retries.

## 0.7.0

- Create and stream stateless Responses. Recover a receipt using the original request keys. Require a verified zero data retention route when needed.
- Use `/v1/messages` with text, streaming, client tools and AI Pay receipts. Read each model’s supported tool choices for Chat and Messages before requiring a function.

## 0.6.0

Included in Swift 0.7.0. There was no separate 0.6.0 release.

- Choose Exa for text queries in `WebSearchOptions`. Set `maxCharacters` or `searchContextSize`. Check `webSearchEngines`, mode prices and result limits on the selected model.
- Automatic search can send the query to Exa. Specify the native engine to keep it with the model provider.

## 0.5.0

Included in Swift 0.7.0. There was no separate 0.5.0 release.

- Add `createBatch` and `createGrouped`, model capability helpers, optional dimensions and ordered Float32 results. Existing single-vector calls are unchanged.
- One request per batch. Results over 1 MiB replay only the original receipt.

## 0.4.0

- Unsupported optional controls previously returned HTTP 400. The gateway now skips them and lists them in `aipay.ignored_parameters`. Set `provider.require_parameters=true` to restore HTTP 400.
- Breaking for exhaustive switches: handle the new `ChatRole.developer` case.
- Read all prompt price tiers and the applied threshold on the receipt. Require a server token quote before retrying a tiered request.
- Continue a conversation with named speakers, developer instructions, assistant refusals and an optional reasoning summary.
- Return the original 422 on `full_input_reserve` without changing keys or reducing the output budget.
- Accept verbosity and provider requirements. Expose skipped fields, text context and reductions of an implicit output limit.
- Use the server's token quote on 422, including zero, and preserve caller options on a single smaller retry.

## 0.3.0

Included in Swift 0.4.0. There was no separate 0.3.0 release.

- Breaking for exhaustive switches: handle the new `ChatStreamEvent.annotations` and `ChatContentPart.videoURL` cases.
- Add web search with `ChatParams.webSearch` (`WebSearchOptions`) or the legacy `ChatParams.plugins` (`WebSearchPlugin`). Read `webSearchMaxUses`, `webSearchPriceUSD` and `samplingParameters` from the model list.
- Read URL citations from `message.annotations` and the `.annotations` stream event. `ChatMessage.assistant(replyingWith:)` sends them back unchanged.
- Read `created` and the optional `cachedTokens`, `cacheWriteTokens`, `reasoningTokens` and `webSearchRequests` usage details. A missing value is unknown, not zero.
- Send inline MP4 using `ChatContentPart.videoURL`.
- Accept generated images up to 12 MiB each and 12 MiB in total per response.
- Use `inputType` to distinguish a query from a document when the embedding model advertises both.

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
