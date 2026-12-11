# skyfree

A computer-use MCP server for macOS. It reads the Accessibility tree and posts mouse and
keyboard events, speaking MCP over stdio. One Swift binary, no account, no background
service, no network calls.

It exists because the computer-use servers I could install wanted a login, a helper daemon,
and a telemetry connection. This needs none of that, and its whole surface fits in one
file you can read in a sitting.

## Status

Early. Built and tested on macOS 26 on a single Mac mini, against Finder, TextEdit, and
System Settings. Universal binary, arm64 and x86_64. It does not sandbox what it drives:
if the Accessibility grant is on, it can act anywhere in the session.

## Requirements

- macOS 13 or newer
- Xcode Command Line Tools (`xcode-select --install`)
- An MCP client that speaks stdio JSON-RPC

## Build and install

```
git clone https://github.com/cbfight/skyfree.git
cd skyfree
make            # universal binary (arm64 + x86_64) into build/
make install    # copies skyfree.app to /Applications and clears quarantine
```

Without the bundle, `make native && ./build/skyfree` works fine when you launch it directly.

## Granting Accessibility

This is the only step that can go wrong, so read it fully.

macOS grants Accessibility to a *process*, not to a crate of code. Two identities matter:

1. The binary itself, when your client launches it directly.
2. The process that spawns it, which macOS calls the responsible process. If your MCP
   client is a Python or Node app, the grant you need is on that runtime, not on skyfree.

Open System Settings, Privacy & Security, Accessibility, click `+`, and add both the
skyfree binary and your client's host process. Switch them on. Authenticate when asked.

Writing rows into `TCC.db` does not work. The user database rows are ignored, and the
system database is read only even for root. Use the toggle.

Verify with:

```
/Applications/skyfree.app/Contents/MacOS/skyfree --doctor
```

It prints `accessibility_trusted: true` and exits 0 when the grant is live, or exits 2
with a note when it is not.

## Client configuration

Hermes, Claude Desktop, and other MCP clients take a command and args. Use the absolute
path to the binary:

```json
{
  "mcpServers": {
    "skyfree": {
      "command": "/Applications/skyfree.app/Contents/MacOS/skyfree",
      "args": []
    }
  }
}
```

If your client cannot grant Accessibility to a child process, run skyfree as its own
responsible process with a unix socket and connect your client to it:

```
skyfree --serve /tmp/skyfree.sock
```

The first connection becomes the stdio channel.

## Tools

| tool | arguments | notes |
|---|---|---|
| `list_apps` | none | running apps, with pid, bundle id, and activation policy |
| `get_app_state` | `app`, `max_elements` | Accessibility tree with element indices and frames |
| `click` | `app`, `element_index` or `x`/`y`, `click_count`, `mouse_button` | index comes from the last `get_app_state` for that app |
| `drag` | `from_x`, `from_y`, `to_x`, `to_y` | 12 interpolated moves |
| `scroll` | `element_index` or `x`/`y`, `direction`, `pages` | wheel events at the target |
| `type_text` | `app`, `text` | activates the app first, then types |
| `press_key` | `app`, `key` | accepts `cmd+n`, or `mods` as an array |
| `set_value` | `app`, `element_index`, `value` | direct AX write |
| `select_text` | `app`, `element_index`, `text` | sets AXSelectedText |
| `perform_secondary_action` | `app`, `element_index`, `action` | e.g. `AXShowMenu` |
| `screenshot` | none | PNG of the full screen, returned as an image block |
| `window_frame` | `app` | x, y, width, height of the front window |

Element indices are only valid for the app whose state you just read. Reading another app
invalidates nothing, but the UI may have moved. Re-read before clicking if the window
changed.

## Security posture

- No network access. No telemetry, no update check, no crash reporting.
- Reads only the Accessibility attributes it lists. It does not read window contents as
  pixels except in `screenshot`.
- Synthesizes input at the HID event tap, which requires the Accessibility grant anyway.
- Secure input fields (password prompts) receive events but their values come back masked.

## Troubleshooting

**`accessibility_trusted: false`** — the grant is missing or attached to the wrong process.
Run `--doctor` from the same parent that launches the server. If it reports untrusted while
the toggle looks on, the toggle is on for a different binary path. Remove it and add the
exact path printed by `which` or `ps`.

**Keys do nothing but clicks work** — the target app was not frontmost. `type_text` and
`press_key` activate the app named in `app` before sending events; if you omit `app`, events
go to whatever is frontmost.

**Element index out of range** — the index came from a different app's state, or the tree
was truncated by `max_elements`. Re-run `get_app_state`.

**Nothing responds after a system update** — rerun `make install` and re-check the toggle.
Ad-hoc signatures change when the binary changes, so the grant can drop.

## Development

```
make smoke     # protocol tests: init, tools/list, error paths, list_apps
make universal # cross-compile both architectures
```

The server is one file, `Sources/main.swift`. Top-level code handles CLI flags, the stdio
loop, and the socket mode. All diagnostics go to stderr so stdout stays valid JSON-RPC.

## Acknowledgements

The tool surface (names and argument shapes) follows the computer-use MCP server that ships
with OpenAI's Codex, which is Apache-2.0 licensed. No code was copied: skyfree is an
independent Swift implementation of the same interface, so the API stays compatible with
clients written for it. The two extras here, `screenshot` and `window_frame`, have no
counterpart there.

skyfree is not affiliated with or endorsed by OpenAI.

## License

MIT. See LICENSE.
