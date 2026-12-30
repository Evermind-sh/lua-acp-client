## What and why

<!-- What this changes, and the problem it solves. Link the issue: "Fixes #123". -->

## Checks

- [ ] The title is a Conventional Commit (`fix: ...`, `feat: ...`); it becomes the release note.
- [ ] Tests cover the change, against the fake agent in `packages/acp/spec/fixtures/` where it talks to an agent.
- [ ] `pnpm check` passes.
- [ ] A change to `acp.process` was tested on Linux as well as macOS.
