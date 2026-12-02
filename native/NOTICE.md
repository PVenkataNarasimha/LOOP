The plugin host in `src/api/plugin` and `src/utils/http.rs` is derived from
BloomeeTunes (https://github.com/HemantKArya/BloomeeTunes), Copyright its
contributors, GNU GPL version 2. Modified for LOOP on 2026-12-01: removed
flutter_rust_bridge, added a JSON C interface and a
stricter plugin unpacker. LOOP is distributed under the same licence.

Modified again on 2026-12-02: plugin network requests are limited to public
http/https addresses (also across redirects), responses to 16 MB, and plugin
storage in size (src/utils/sandbox.rs).
