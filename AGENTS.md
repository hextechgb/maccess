# Instructions for AI agents (Claude, ChatGPT, others)

1. Pull the latest `main` and read `STATUS.md` before changing anything.
2. The wire protocol is specified in `docs/PROTOCOL.md` and implemented twice: Swift (`Shared/Wire.swift`, `Shared/SecureChannel.swift`) and C# (`windows/Deskport.Core`). Change all three together, bump the protocol version, and keep `docs/protocol-v2-vectors.json` passing on both (`dotnet test` in `windows/`, ⌘U in Xcode).
3. Apple apps: Swift 5 language mode, iOS 17 / macOS 14 minimum, Apple frameworks only. Windows host: .NET 8; only small, well-known NuGet packages (currently QRCoder, System.Security.Cryptography.ProtectedData); FFmpeg is an external program, not bundled.
4. Never commit signing identities, team IDs, passwords or pairing secrets.
5. Before you finish, update `STATUS.md` (checklist and handoff log) and push.
6. If a request conflicts with the direction recorded in `STATUS.md`, flag it instead of silently following it.
