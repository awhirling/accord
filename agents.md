# Working with Accord

Accord is pre-alpha and has no users. Backward compatibility with older builds is unnecessary. Prefer the simplest design for the current project. When changing an API, file format, or workflow, update the callers, tests, and documentation together. Skip legacy code paths, compatibility shims, and migrations unless explicitly requested. Preserve existing data and work.

For edits under `src`, use [`.build/build --author`](readme.md#development) from this checkout. Start with `.build/build --author focus NAME --outline` or `--body`. Keep the snapshot from the view you reviewed. Send a proposal to `.build/build --author change --out NEW_DIR` or an expression to `.build/build --author replace NAME PATH SNAPSHOT --out NEW_DIR`. The draft preserves file boundaries and checks the regenerated readers. Compare it with `src` and apply only the intended changes. Run the relevant tests separately.
