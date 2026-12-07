# Android Gemini Live preview

Base: MyMausApp 1.2.0, commit 3292e3e. The computer selects the Live provider; select Gemini on OpenMausBot and use an admin-paired Android phone. The phone uses only the ephemeral session token and the existing authenticated relay. The permanent Gemini key stays on the computer. No server changes or additional Dart dependencies are required.

## Validation

- Mac static analysis: no issues; 404 unit/widget tests passed, 8 fixture-based tests skipped in this run (passed on the original baseline).
- Android debug APK built and signature verified on Mac.
- Gemini duplex, mute, interrupt, transcript/delegation ordering and endpoint checks tested with simulated audio, WebSocket and relay. Original Live call tests passed.

## Physical-device acceptance (not yet tested)

1. Pair with OpenMausBot v0.1.186 as admin. Select Gemini and start a foreground voice call.
2. Confirm microphone permission, two-way audio, spoken interruption, transcripts, mute, speaker/earpiece and hangup.
3. Ask the bot to perform a harmless task; verify the actual agent receives it and the result is spoken.
4. Switch the computer back to OpenAI and verify existing GPT-Live.
5. Check a provider disconnect/reconnect, microphone release and repeated calls.

Limitations: Android foreground preview only. Background/lock-screen microphone foreground service, app-scoped call ownership, iOS Gemini audio and complete session-resumption edge cases are not yet validated or delivered. Hardware audio routing/AEC and real Gemini calls require a device. The build uses ordinary debug signing; a different debug signer may prevent upgrading a previous APK in place. Do not uninstall or clear existing app data without the user's approval. A stable preview signing strategy is needed for repeatable in-place updates.
