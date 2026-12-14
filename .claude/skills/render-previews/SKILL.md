---
name: render-previews
description: Render the SwiftUI #Previews a change touches with Xcode's RenderPreview (the Xcode MCP), save the PNGs beside a short index, and list changed views that have no preview. Use before a DRAFT-visual commit is called done, on every branch with layout changes before it merges, and at an RC visual pass. Evidence for the owner's visual pass, never a sign-off.
argument-hint: "--dir DIR [--base BASE] REF"
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/render-previews *)
---

# Render previews

The Xcode MCP (`xcode` server) renders a `#Preview` to a PNG with the real compiler and SwiftUI,
which a reading of the code cannot do. This skill makes that a routine step. `DIR` is the fixed
preview folder named in the private notes (`CLAUDE.local.md`); Xcode asks the owner once per folder,
so always use that one.

1. `${CLAUDE_SKILL_DIR}/scripts/render-previews prepare --dir DIR REF` checks `REF` out in `DIR`
   (detached, reused). It refuses a folder with uncommitted changes.
2. `XcodeOpenWorkspace` on `DIR/app`, then `XcodeSwitchScheme` to `JamfReportsKit` with the
   returned `workspaceIdentifier`. If Xcode answers that it is waiting for approval, stop and tell
   the owner which folder: never approve it yourself (`xcrun mcp-server approve` is theirs).
3. `${CLAUDE_SKILL_DIR}/scripts/render-previews list --dir DIR --base BASE` prints
   `<Xcode path> <index> <name>` per preview in the files changed since `BASE`, and `NO-PREVIEW
   <path>` for each changed view file with none. Without `--base` it lists every preview.
4. For each preview line call `RenderPreview` with `sourceFilePath` = the Xcode path,
   `previewDefinitionIndexInFile` = the index, the `workspaceIdentifier`,
   `previewVariantOverrides: {"Color Scheme": "Dark Appearance"}` (the app is dark only) and
   `timeout: 300`. One call at a time: renders share one Xcode. Copy `snapshot.path` to
   `OUT/<file>-<index>.png` and look at it.
5. A render that errors is a finding, not noise: an `XCPreviewAgent crashed` with a frame in this
   app's code is a crash in that view's preview data or the view itself. Record the preview, the
   first app frame and the error kind, and send it to whoever owns the change.
6. A `NO-PREVIEW` file whose layout the change touched gets a preview in the same change: inside
   `#if DEBUG`, demo data, `.preferredColorScheme(.dark)`, framed at
   `PageScaffold.minSupportedWidth`, one `#Preview` per state worth seeing (empty, worst case,
   long names). Then render it.
7. Write `OUT/README.md`: the ref, the base, one row per preview (name, PNG, rendered or the
   error), and the `NO-PREVIEW` list with what was done about each. `OUT` is outside the repo (the
   review folder in the private notes, or the session scratchpad). Then `XcodeCloseWorkspace`.
   Leave `DIR` in place.

Limits:
- Languages: `previewLocalizationOverride` lists no languages, because the string catalog is
  compiled by `build-app.sh`, not by the package. Use `LocalizationLayoutTests` for languages.
- A workflow runs this in one agent, never in parallel agents, and only one session renders at a
  time.
- PNGs and their paths never go into a commit or a PR.
