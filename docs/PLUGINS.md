# Writing plugins for LOOP

LOOP runs `.bex` plugins: WebAssembly components with a small JSON manifest.
The format and interfaces are those of the BloomeeTunes plugin system, so
plugins from the [bloom-factory](https://github.com/kojima-ui/bloom-factory)
repository work unchanged. Its sources are the best examples to start from.

## Package format
A `.bex` file is a zstd-compressed tar archive holding exactly:

| File            | Limit  | Contents                                  |
|-----------------|--------|-------------------------------------------|
| `manifest.json` | 256 KB | id, name, type, version, description      |
| `plugin.wasm`   | 32 MB  | a WebAssembly component (starts `\0asm`)  |

Other entries are ignored; links and folders are rejected, and the whole
archive may unpack to at most 64 MB.

```json
{
  "id": "lyrics-provider.yourname.example",
  "name": "example-lyrics",
  "type": "lyrics-provider",
  "version": "1",
  "description": "What it does, in one line"
}
```

- `id`: letters, digits, `.`, `_` and `-`; at most 128 characters; it must not
  start with `.` or contain `..`. Use `<type>.<publisher>.<name>`.
- `type`: one of `content-resolver` (music source), `content-importer`
  (playlist importer), `chart-provider`, `lyrics-provider`,
  `search-suggestion-provider`. Each type has its own WIT world; the host
  bindings in `native/src/api/plugin/adapters/<type>/bindgen.rs` show the
  exact functions a plugin must export.
- `version`: raise it for each release; LOOP offers an update when a
  repository lists a higher version than the one installed.

## What a plugin can do
Plugins are untrusted. They run in the wasmi interpreter with no WASI, so they
have no files, environment, clock beyond a timestamp, or sockets. They can call
only these host functions:

| Function                  | Limits                                          |
|---------------------------|-------------------------------------------------|
| `http-request`            | `http`/`https` to public addresses only; no `localhost`, `.local`, private, link-local or carrier-NAT addresses, also after redirects; 30 s timeout; 16 MB response |
| `storage-get/set`         | in memory for the session; 512 keys, 1 MB per value, 8 MB in total |
| `random-number`           | –                                               |
| `current-unix-timestamp`  | –                                               |

A call that takes longer than 45 seconds is reported as timed out to the user.
Users can turn a plugin off without removing it, and see its recent calls and
errors in LOOP's plugin page.

Note: the address check applies to the address in the URL. A public host name
that resolves to a private address is not caught yet.

## Publishing
Publish the `.bex` as a GitHub release asset: LOOP then verifies its SHA-256
against the digest GitHub reports before installing. List it in a repository
JSON that users add in LOOP:

```json
{
  "name": "My plugins",
  "description": "",
  "plugins": [
    {
      "id": "lyrics-provider.yourname.example",
      "name": "example-lyrics",
      "type": "lyrics-provider",
      "version": "1",
      "description": "What it does",
      "download_url": "https://github.com/you/repo/releases/download/v1/example.bex"
    }
  ]
}
```

Download links must be `https`. Users can also install a `.bex` file directly.

## Compatibility
LOOP keeps the BloomeeTunes plugin interfaces unchanged. If they ever have to
change, the manifest's `manifest_version` will be used to tell old and new
plugins apart, and this page will describe the migration.
