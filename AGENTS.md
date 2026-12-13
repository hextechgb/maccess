# Instructions for AI agents (Claude, ChatGPT, others)

1. Pull the latest `main` and read `STATUS.md` before changing anything.
2. Keep the wire protocol in `Shared/Wire.swift` the same for both apps. If you change it, bump `Tether.protocolVersion` and update both sides in the same commit.
3. Swift 5 language mode, iOS 17 / macOS 14 minimum. Apple frameworks only, no third-party dependencies.
4. Never commit signing identities, team IDs, passwords or pairing secrets.
5. Before you finish, update `STATUS.md` (checklist and handoff log) and push.
6. If a request conflicts with the direction recorded in `STATUS.md`, flag it instead of silently following it.
