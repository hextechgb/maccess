# CLAUDE.md

Read `AGENTS.md` and `STATUS.md` before doing anything; they are the shared rules and the single source of truth for every AI and machine working on this repo.

Workflow across machines (cloud sessions, Mac, PC):
- Start: `git pull` on `main`, read `STATUS.md`.
- Work on a short branch (`claude/<topic>`, `chatgpt/<topic>`), merge to `main` when it builds.
- Finish: update `STATUS.md` (checklist + handoff log), commit, push.

Build: Mac and iOS apps need Xcode on the Mac (`./setup.sh`, then the DeskportMac and DeskportPhone schemes). Cloud sessions can edit but not compile them.
