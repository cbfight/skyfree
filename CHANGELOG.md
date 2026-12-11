## Unreleased

- Publish tool annotations (`readOnlyHint`, `destructiveHint`, `idempotentHint`,
  `openWorldHint`) on every tool, matching the interface the Codex server exposes.
  Hosts may ignore them; they change no behaviour in clients that do.

# Changelog

## 1.0.0

First release.

- MCP server over stdio with 12 tools covering read, click, drag, scroll, type, key,
  set value, select text, secondary actions, screenshot, and window geometry.
- Accessibility grants verified by `--doctor`; diagnostics on stderr only.
- Element-index targeting backed by a per-process cache filled by `get_app_state`.
- AX messaging timeout of 3 seconds so a wedged app cannot hang the server.
- Unknown tools and malformed JSON return proper JSON-RPC errors.
- Universal binary build (arm64 and x86_64), ad-hoc signed app bundle, unix socket mode.
