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

### Downloads and offline copies
Every music source can download. LOOP saves a song through the same plugin
that plays it, in this order:

1. **Download links.** A content resolver may export one more function in its
   `data-source` interface, next to `get-streams` and with the same types:

   ```wit
   get-downloads: func(id: string) -> result<list<stream-source>, string>;
   ```

   It returns links for saving the song (a direct file, or a file from the
   service's own download API) with any headers it needs. LOOP asks a plugin
   whether it has this export when it loads it.
2. **The playback stream.** Otherwise LOOP saves the audio that `get-streams`
   returns, choosing a single file over an HLS or DASH playlist when the
   plugin offers both. Plugins made before downloads existed work this way
   with no changes.
3. **Another source.** If the source's server refuses the file (for example
   YouTube links that stop after the first megabyte), LOOP saves the same song
   from another installed source instead, matched by title, artist and length.
   The saved file then plays for the original song too.

A plugin can keep its source streaming only in its manifest:

```json
{
  "capabilities": {
    "download": false,
    "offline_cache": false
  }
}
```

- `download: false`: the download button offers another source or importing a
  file instead.
- `offline_cache`: whether Smart downloads may keep frequently played songs
  offline. It follows `download` when left out.

LOOP downloads exactly the link it is given. It does not decrypt, unlock or
rewrite anything, and it refuses HLS or DASH playlists, web pages and other
responses that are not an audio file.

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
