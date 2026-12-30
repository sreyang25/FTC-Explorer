# Ask FTC Explorer

Ask is the starting point for questions about other FTC teams. A scout can start from a blank chat, a team, an event, or a match. The app should distinguish FIRST data, calculated statistics, model projections, and observations from footage.

## Phases 1–3

1. **Navigation and context** — Explore, Rankings, Ask, Events, and Predictor are the five tabs. Explore opens Profile, where scouts can set My team. The sparkle button on a team, event, or match opens a focused chat.
2. **Conversation** — Apple Foundation Models chooses structured lookups and explains their results on device. Swift controls the data access and arithmetic. Chat history is local. Scouts can stop generation, open an earlier chat, or delete one. On devices where the model is unavailable, Ask offers direct team-number comparisons and contextual data shortcuts.
3. **Scouting evidence** — Reuse the app’s competition store, ratings, world rankings, match predictor, and alliance tools. Numbered cards link back to detail views. Follow-ups can reference earlier cards. The app checks citation indices and numeric tokens before displaying generated points. Those checks cannot establish whether every interpretation is correct.

FTC lookups still need the app’s configured data services. The assistant adds no paid inference API or external chat service. Saved answers reflect the time of the lookup. Opening a source may retrieve newer data.

## Verification

Run `sh tests/run_ask_checks.sh` from the repository root with Xcode selected on a Mac that supports the Foundation Models framework. The script uses the saved FTC match fixture and a local test transport. It exercises the lookup and chat code independently of language generation.

Before release, test a full conversation on an eligible device with Apple Intelligence ready. Compare answers and citations with the linked screens. Include questions with different wording, ambiguous team names, repeated playoff numbers, incomplete results and unavailable video. Check “the second match” after reopening a chat and “my team” after changing Profile. Test a device without model availability as well.

## Later phases

4. Process authorized organizer recordings and available livestream footage outside the app. Use a local vision model to propose match segments. Limit the scout review queue and publish only reviewed clips.
5. Search confirmed clips directly from Ask. Return multiple relevant moments when available, each with in-app playback bounded to the clip. Preserve the team, event, match, and original source for each.
6. Support follow-up questions about the selected clips and team comparisons. Ground visual claims in the reviewed footage, explain coverage gaps, and retain useful scout preferences with user control.
