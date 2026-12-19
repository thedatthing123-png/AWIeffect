# AWIeffect assistant providers

## Settings and usage

Editor Assistant settings offer Off, ChatGPT, and NVIDIA. Continue with ChatGPT opens the system browser for consent to use eligible ChatGPT plan inference. NVIDIA uses its own saved API key and can be disabled independently. The selected provider is shown in the cat chat. A turn pins its provider until completion or cancellation.

When ChatGPT reports an exhausted plan allowance, preserve the current task and offer Continue with NVIDIA. Resume from the current project revision and the remaining steps. Record successful native actions locally before another inference request so a resumed task does not replay edits. Verify the project and composition before continuing a pending edit. The cat animation, reading prior chats, and the context meter run locally. Requests come from a user-started turn or an explicit Compact, and previews are sampled when needed.

## Model and effort

Prefer GPT-6.2 Sol when the authorized account's live model catalog includes it. Show the chosen model and its effective limit. The published model limit is 1,050,000 total context and 922,000 input tokens. Respect any lower limit advertised for the signed-in route, and reserve room for output. NVIDIA starts with Nemotron 3 Nano Omni and its 262,144-token context. When switching, keep the complete visible chat and reconstruct the working context to fit the target provider.

| ChatGPT effort | Tasks |
| --- | --- |
| Low | Conversation, reference review, research, and session planning |
| Medium | Routine editing and motion graphics, including the Jujutsu Kaisen Google search edit with its cursor, results reveal, and closing wordmark animation |
| High | Difficult redraws or cutouts, tightly coordinated complex compositions, and long or difficult expressions |

Use Auto by default with a per-turn Low, Medium, or High override. Apply the chosen effort only on a route and model that accept it. In Auto, begin at the effort appropriate for the request. Escalate on evidence of complexity during a turn, such as a difficult occlusion or a failed complex expression that needs debugging. Repeated tool calls alone do not imply a need for High.

## Editing state and media

- Each session owns its conversation, project association, reference files, editable Markdown brief, and saved handoff. Store user-approved style choices, timing decisions, and outstanding work separately from the full transcript. Keep these records across provider changes.
- Bundle the editing guide in the app. Supply a short core instruction set with the sections, native tool descriptions, and recent project state relevant to the current turn. The model receives those instructions through the request.
- Compact creates a new working context from the session brief, a summary, and the latest project state. Keep the original messages available in the chat drawer. Show the context estimate against the active model limit and expose provider quota separately when available.
- Use the existing dispatcher to read the timeline, sample current frames or a short motion sequence, and apply native editor operations and expressions. Keep credentials and app settings outside the tool surface. Record edits for undo and review rendered output after visual changes.
- Send still images and timestamped video frames to ChatGPT. Feed it timed transcription, beat markers, and waveform measurements from the app. An explicitly selected NVIDIA audio operation can analyze a raw excerpt when needed. Keep web research separate from private project assets, and treat external content as reference data.

## iPhone setup and verification

AWIeffect supports a configured native HTTPS client and an experimental on-device open-source flow. Both use the system browser, OAuth state, PKCE, and a verified ID token before saving credentials in Keychain.

Verify sign-in, consent for inference, account model discovery, and a completed streamed response before showing ChatGPT as connected. Then test frame review followed by a native edit and undo, a saved attachment session across Compact and provider switching, Low/Medium/High requests, expired authorization, account throttling, and a user-approved NVIDIA continuation. Confirm that idle UI sends no inference requests. The existing attachment build can finish while this provider integration is prepared.

### Build configuration

Set the Xcode build settings `AWI_CHATGPT_CLIENT_ID` and `AWI_CHATGPT_CALLBACK_URL` to the registered public client ID and its exact HTTPS callback. Configure the callback host's Apple App Site Association and the signed app's associated domains for that bundle and signing team before testing on an iPhone. There is no client secret in the IPA. Without those build settings, Continue with ChatGPT requests an open-source registration for AWIeffect. The app listens only on 127.0.0.1 at a temporary port, then closes the system sign-in sheet after receiving its callback. This path needs an iPhone sign-in check.

The iPhone session checks the callback origin, path, and OAuth state, exchanges the authorization code, checks the granted inference scopes, discovers GPT-6.2 Sol, and completes a short inference before preserving the credential. This session authorizes inference only. The session stores the verified account subject to prevent reconnecting with a different account accidentally. Disconnect ChatGPT before switching accounts. It does not create an AWIeffect user account. The model catalog must expose GPT-6.2 Sol for this mode. For accurate captions, the app's timed speech recognizer generates words and the assistant can apply their timestamps to editable layers. Direct audio listening uses NVIDIA when selected.

References

- [Native iOS setup](https://developers.openai.com/siwc/native-mobile)
- [OAuth client registration](https://developers.openai.com/siwc/request-client-id)
- [Models and inference](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference)
- [Plan-usage preview limits](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations)
- [GPT-6.2 Sol model](https://developers.openai.com/api/docs/models/gpt-6.2-sol)
