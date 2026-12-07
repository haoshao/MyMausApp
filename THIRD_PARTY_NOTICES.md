# Third-party notices

## OpenMausBot

Copyright 2026 Milind Soni and OpenMausBot contributors. Licensed under the Apache License, Version 2.0. A copy is in [`assets/app-frame/LICENSE.openmausbot`](assets/app-frame/LICENSE.openmausbot), and the app also shows it in Settings.

These parts of MyMausApp come from the public [OpenMausBot](https://github.com/milind-soni/OpenMausBot) repository:

- **`assets/app-frame/app-host.html`**: the in-chat app host, copied from [`shared/app-frame/app-host.html` at cb72ca1](https://github.com/milind-soni/OpenMausBot/blob/cb72ca1c52348db5e3a502c8c08ef11cff7b0a17/shared/app-frame/app-host.html).
- **`lib/settings/app_skin.dart`**: skin colours adapted from the desktop [`src/styles.css` at cb72ca1](https://github.com/milind-soni/OpenMausBot/blob/cb72ca1c52348db5e3a502c8c08ef11cff7b0a17/src/styles.css), with the values shifted slightly and the skins renamed.
- **Logic ported to Dart** from the server and from the Android app that was published in the same repository (sources at [900ec19](https://github.com/milind-soni/OpenMausBot/tree/900ec19a61ecc10b3d34a7af07c9bf6b2bb66ac0)):
  - `lib/features/routines_rules.dart`: `shared/routines.ts`, `shared/routine-schedule.ts`, `shared/cron-label.ts`, `android/app/.../ui/RoutineRules.kt` and `android/core/.../core/RoutineCalendar.kt`
  - `lib/features/profile_rules.dart`: limits from `shared/bot-profile.ts`
  - `lib/features/activity_rules.dart`: the activity line format from `shared/activity.ts`
  - `lib/voice/dictation.dart` (`DictationText`): `android/core/.../core/Dictation.kt`
  - `lib/share/share_payload.dart` (`ShareLimits`): `android/app/.../ui/SharePolicy.kt`
  - `lib/chat/cards_approval.dart`: the card layout rules from `android/core/.../core/ApprovalCard.kt`
- **`lib/voice/gemini_live.dart`**: Gemini session and relay protocol adapted from [`src/lib/live-call-gemini.ts`](https://github.com/milind-soni/OpenMausBot/blob/e1cc6a290d024203be40f41928f5cf1ee3ba83b6/src/lib/live-call-gemini.ts) and [`src/lib/live-call-fish.ts`](https://github.com/milind-soni/OpenMausBot/blob/e1cc6a290d024203be40f41928f5cf1ee3ba83b6/src/lib/live-call-fish.ts).
- **Tests and test tools:**
  - `test/fixtures/openmausbot_e2e_v1.json`: a subset of the public v1 encryption test vectors, from [`companion/src/e2e/vectors/v1.json` at e1cc6a2](https://github.com/milind-soni/OpenMausBot/blob/e1cc6a290d024203be40f41928f5cf1ee3ba83b6/companion/src/e2e/vectors/v1.json).
  - `test/fixtures/widget_samples.json`: the widget samples from `shared/widget-samples.ts`, normalized by the server's own widget parser.
  - `tools/qa-fakes/`: adapted from the server's test fakes (`server/testing/`).

The code was rewritten in Dart where it was ported. Changes are not marked line by line.

## speech_to_text

`third_party/speech_to_text/` is a patched copy of [speech_to_text 7.4.0](https://pub.dev/packages/speech_to_text/versions/7.4.0), Copyright (c) 2019 Corner Software Development Corp., under the BSD 3-Clause License in [`third_party/speech_to_text/LICENSE`](third_party/speech_to_text/LICENSE). Its README lists the change.

## Fonts

- **IBM Plex Sans**, Copyright © 2017 IBM Corp. with Reserved Font Name "Plex", under the SIL Open Font License 1.1 in [`assets/fonts/OFL.IBMPlexSans.txt`](assets/fonts/OFL.IBMPlexSans.txt).
- **Noto Sans KR**, Copyright 2014-2021 Adobe, with Reserved Font Name "Source", under the SIL Open Font License 1.1 in [`assets/fonts/OFL.NotoSansKR.txt`](assets/fonts/OFL.NotoSansKR.txt).

## Trademarks

OpenMausBot, MausBot and the MausBot mascot are trademarks of Supamaus Software Private Limited. MyMausApp uses the names only to say which server it works with. It is an independent project, not affiliated with or endorsed by Supamaus Software Private Limited or the OpenMausBot maintainers.
