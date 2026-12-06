---
title: "Complete Markdown saves"
tags: [api, filesystem]
---

## Complete Markdown saves

`Note.RAW_CONTENT_VERSION == 2` identifies support for the following options on the existing `note:save()` method:

```lua
note:save { raw_content = validated_markdown, root = canonical_root, exclusive = true }
```

`raw_content` is a complete string written byte for byte. It does not parse or reconstruct frontmatter, normalize reserved properties, change line endings, insert a final newline, apply templates or run frontmatter callbacks. It cannot be combined with `content`, `update_content`, `frontmatter` or `insert_frontmatter`. The caller validates its complete Markdown payload and destination scope. Returned lines are a split view of the supplied string, not a serialization step.

`exclusive=true` requires raw_content and refuses an occupied destination using an exclusive filesystem open. Without exclusive, overwriting retains the existing file mode. A modified loaded destination buffer always rejects raw saves, including with `check_buffers=false`. Existing body-oriented save behavior is unchanged. `check_buffers` controls post-save checktime only in raw mode.

Writes remain non-atomic. Open, write, and close errors propagate; descriptors are closed after attempted writes, including thrown errors. A reported failure can follow file creation, truncation or partial bytes and must not be treated as safe to retry. A later checktime error also occurs after disk publication. Cache refresh is a separate caller responsibility. No temporary-file or transaction mechanism is added.

Raw saves require a canonical absolute `root` and a destination strictly below it. The native writer walks root and parent components using directory descriptors and `openat` with NOFOLLOW, DIRECTORY and CLOEXEC. The final descriptor is opened with NOFOLLOW, NONBLOCK and CLOEXEC, checked as regular before truncation; exclusive creation also uses EXCL. The parent must already exist. No raw pathname resolve/reopen or directory creation occurs. Linux and macOS on x64/arm64 are supported; other platforms fail closed. This preserves in-place non-atomic overwrite semantics and mode while refusing symlink traversal even when directories are swapped after caller preflight. Version 1 implementations are not confined and must be refused by callers requiring this contract.

Confinement flags are selected by the exact OS and architecture pair, never OS alone:

| ABI | DIRECTORY | NOFOLLOW | CLOEXEC |
| --- | ---: | ---: | ---: |
| macOS x64 | 1048576 | 256 | 16777216 |
| macOS arm64 | 1048576 | 256 | 16777216 |
| Linux x64 | 65536 | 131072 | 524288 |
| Linux arm64 | 16384 | 32768 | 524288 |

Other ABI pairs refuse before any open. Linux arm64 overrides the generic Linux header values. Platform flag selection has stub coverage; native execution evidence is macOS arm64 only, not Linux qualification.
