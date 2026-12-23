# Folio · Native Linux editor

**15 December 2026 · Design approved · F1 to F5 built (23 December 2026), F6 in part: see §4**

Open a directory, pick a file, type, find a passage anywhere in the directory and get back to the same cursor. Folio should feel as direct as a terminal editor, with a comfortable reading view one key away.

**First deliverable** — run `folio ./fixtures/journal/binsar.md` in a KDE Wayland session, edit a real file with Vim keys, scroll, save with `:w`, quit and reopen it. Prove input, layout and safe file handling together before building the rest of the workspace.

## 1. What to build

| Reference | Use |
| --- | --- |
| [write.html](design/write.html) | **Approved.** Source of truth for visuals, shortcuts, sample notes, theme values, file-specific fonts and interactions. |
| `prototype.html` (local only, not in git) | Original experiment, kept for comparison. It gives context for rich text. Its page design is retired. |

Approved file SHA-256 `80dea7b6a5b842c427824c81ac84e056340e15b65c84e462608183887f70acd2`. Keep this reference intact. Use a fresh browser profile to see the initial state without saved prototype notes. Browser storage and download behavior were for the demo. Native Folio opens and saves actual files.

- **Platform.** Zig 0.17.1, Linux 6.0+, KDE Plasma on Wayland first. One workspace per window. CPU drawing through zui. No phone target, web runtime, required background process, cloud account or dependency on a Neovim install.
- **Files.** UTF-8 Markdown (`.md`, `.markdown`) and plain text (`.txt`). Opening a directory shows its tree. Opening a single file uses its parent as the workspace. A bare launch offers the last accessible workspace or a folder picker. Never scan the whole home directory on startup by default.
- **Editor.** Source-first, Vim enabled by default with a normal editing option. Soft wrapping, line numbers, active line, block cursor, undo, selection, clipboard and mouse support. Per-tab position and scroll. Markdown syntax colors and a formatted reading view.
- **Organization.** Collapsible folders and sidebar, tabs, tags, find in file and search across the workspace. Search includes unsaved edits and unopened files.
- **Scope.** Deliver the approved experience first. Rich formatting uses Markdown with visible source and a reader. Selection-specific fonts are a separate follow-up in §7. Keep a plugin system, terminal, LSP, sync, embedded browser and generic document database out of this build.

### Visual decisions to preserve

| Area | Approved behavior |
| --- | --- |
| Writing area | The editor alone is square and flush to its edges. No padded frame. Keep the compact line spacing and gutter. |
| Top and bottom | Soft 5 px tabs, muted toolbar, small rounded Normal badge, plain position indicator. No angled status bar. |
| File tree | Compact rows, about 24–26 px at normal scale. Highlight only the filename with the theme accent behind the letters. No full-row pill or edge stripe. Hover changes foreground. |
| Menus | Same restrained shape and density as the reference. Theme and font menus have a light 9% shadow. Hover or arrows preview, Enter or click confirms, Escape or outside click restores. |
| Themes | Gruvbox Hard by default, Tokyo Night, Nord, Everforest, Catppuccin Mocha, Rosé Pine Dawn. Copy the reference colors and state mappings once into typed tokens. |
| Typography | JetBrains Mono for controls, line numbers, code and the default document. Inter, Geist and Ubuntu selectable per file for writing and reading. Switching files restores each choice. |
| Distraction-free | Hiding the sidebar reclaims all its width. Focus mode also removes tabs, footer and line numbers. Leaving restores the exact prior layout. Reading mode is independent. |

At the start of work capture the reference at 920×724 with the tree hidden, 1280×800 with it open and a narrow 728 px window. Include a wrapped line, a selected file, a font menu and the light theme menu. Compare native screenshots at matching logical sizes. Check geometry and visual weight by eye. Use byte comparisons between native full and partial renders. Browser and zui font rasterization can differ.

## 2. The zui boundary

Inspected local zui `0.2.0-dev` at `83e93d0950991557f1a9a237fc08c0afde941f358092a70cf0212c746e02cdf5`. Start with the sibling checkout for development. Before a reproducible build, pin the tested, published revision and Zig package hash in Folio's manifest. Record the actual revision in benchmark reports.

| Evidence in zui | Decision for Folio |
| --- | --- |
| `examples/hello/main.zig`, `src/surface/loop.zig`, `src/run/root.zig` | Own a small app loop using `surface.Display`, `Toplevel`, `Loop`, `input.Seat` and `Ui`. Reuse zui's surface, frame pacing, draw list, text renderer and damage system. |
| `src/run/root.zig` → `translate`, `src/ui/event.zig` | The convenience runner omits wheel motion and most letter shortcuts. Route seat events before translation. Use the standard translation for ordinary controls. One event has one owner. |
| `src/input/typing.zig`, `src/ui/typing.zig` | Use xkb, Compose, repeat and `Seat.takeCommit`. The UI queue holds 64 items and 4,096 bytes and can drop overflow. Consume document input independently of paint. Stream paste into one checked transaction. |
| `src/text/root.zig`, `layout.zig`, `render.zig` | Use `text.Pen`, `Fonts`, `GlyphCache` and the renderer. `graphemePrefix` cuts a prefix. It does not provide a full editable caret map. Request a small, tested public grapheme iterator over zui's existing breaker if needed. |
| `src/ui/ui.zig`, `src/ui/testing.zig`, `src/surface/testing.zig` | Use zui layout and controls for the shell. Give the editor a resolved clipped rectangle and draw only visible rows. Use headless and scripted compositor tests. |
| zui `NEXT_PLAN.md` M4 and M5 | Scroll regions, a single-line field and clipboard support are planned there. No need to wait for a general multiline editor. Coordinate reusable work before adding public APIs. |

**Library work stays small.** First check the pinned revision for equivalent work. Good upstream candidates are grapheme iteration, nonblocking Wayland text clipboard and a reusable input field for search. Give each an isolated test and a separate review. Folio owns Vim, documents, Markdown, tags, search and session policy. Never copy zui internals into Folio or change public types just to pass an app test.

### Native event and render path

1. Dispatch window and seat messages. Apply focus and pointer capture using the last successfully displayed layout. Handle the frontmost picker, command prompt, editor or sidebar in that order. A consumed shortcut cannot also insert its letter.
2. Drain committed text after dispatch and repeat. Normal mode interprets commands, Insert accepts committed UTF-8. Respect dead keys, AltGr and cancelled Compose sequences. Record edits even when frame callbacks pause. Keep input timestamps separate from frame timestamps.
3. Apply completed file jobs on the UI thread. A single bounded worker starts with indexing and file IO. Wake the loop through its queue. Tag results with workspace, document revision and query generation. Discard stale results. Prioritize saves over scanning.
4. Call the surface check before scheduling its deadline. Build only on damage, resize or a due interaction when the surface is ready. Keep the last good hit map on a failed frame. No busy polling, hidden rendering or continuous cursor timer. Use a steady block cursor by default.

## 3. Data and correctness

These are proposed engineering choices. Resolve them with the first fixtures and measurements.

| Proposed location | Responsibility and invariant |
| --- | --- |
| `src/main.zig`, `src/platform/` | CLI paths, Wayland loop, file chooser, clipboard and window close. Never bypass the dirty-file decision. |
| `src/document/` | UTF-8 buffer, line index, grapheme stops, selection, revisions, transactions and undo. No window or font dependency. |
| `src/editor/` | Motions, operators, modes, commands, register and editing actions. Keyboard and mouse produce the same edit operations. |
| `src/view/` | Visible rows, styled runs, wrapping, hit testing, caret, tree, tabs, status bar, pickers and themes. No file writes during drawing. |
| `src/workspace/` | Stable file identities, open buffers, disk snapshots, watches, session preferences and recovery. |
| `src/markdown/`, `src/search/` | Source spans shared by highlighting, reading and tags. Cancellable search with byte ranges and short snippets. |
| `tests/`, `bench/` | Synthetic workspaces, replayable input, native goldens, failure injection and repeatable workloads. |

### Text, layout and fonts

- Begin with a UTF-8 gap buffer and line-start index behind a small replace/read API. Use byte offsets internally, grapheme boundaries for edits and visual coordinates only for hit testing. Keep the desired horizontal position when moving vertically. Compare random edits and undo against a simple flat byte array. Consider a piece tree only if distant edits or index maintenance miss the measured budget.
- Hold a document once. Tabs keep view state and refer to a stable document ID. Group an insertion session, paste or Vim operator into one undo transaction. Track the saved revision independently of undo depth. Only mark clean when that exact revision is on disk.
- Compute grapheme stops, glyph advances, Markdown runs and wrap breaks once for each affected visible line. Use the same positions for painting, selection, mouse clicks, Vim navigation and the block cursor. A proportional font rules out `column × cell width`. Handle tabs, empty lines, soft wraps, trailing spaces and a final newline. Anchor scroll to source text through reflow.
- Cache by document, line revision, style, font, size, scale and wrap width. Keep visible lines plus a small overscan and a bounded cache. Edit one line without reshaping the whole file. Recompute multiline Markdown state until it converges. An exceptionally long line needs incremental measurement with cancellation.
- Source licensed TrueType faces for the four families and include the notices. The browser uses WOFF2. Verify actual native outlines, widths, italics and bold. zui currently has 16 face slots. Four families × four styles exhaust them. Share JetBrains Mono with the shell, load faces on demand and resolve by family and style explicitly. Budget any fallback work separately.
- Preserve all input bytes even for unsupported glyphs. Test combining marks and emoji sequences as indivisible edits. zui currently lacks complex shaping and automatic font fallback. Track missing glyphs, bidirectional layout and IME preedit as explicit coverage gaps. Never claim script support from byte round trips alone.

### Disk, conflicts and recovery

- Native saves are explicit with `:w` or Ctrl+S. Recovery snapshots live privately under XDG state. Keep the workspace free of app metadata. Preserve BOM, LF, CRLF, mixed endings and final-newline state. No whitespace cleanup. Unsupported encoding, binary data and unsafe file types get a clear read-only result.
- On open, record file identity and content fingerprint. Recheck before replacing the file. Use a same-directory temporary file, complete writes, preserve supported permissions and metadata, sync, rename, then sync the directory. Avoid replacing symlinks or breaking hard links silently. If a safe save is unavailable, offer Save As. On failure keep unsaved bytes available and report the actual outcome.
- Serialize saves per document. If typing continues during a save, mark only the written revision saved. File watches are hints. Revalidate on focus and save. If the disk version changed, preserve both versions and offer compare, reload or save a copy. Test concurrent writers and document the remaining check-to-rename race.
- Keep a debounced recovery copy of unsaved edits, including untitled buffers. On restart offer recovery without overwriting disk. Tab close, window close and quit all share Save, Discard and Cancel. Never silently evict a dirty document.
- Persist theme, Vim preference and workspace state separately from note bytes. Key font choice, scroll and cursor by workspace and normalized relative path. Carry them across in-app renames. Handle two files named `notes.md` independently. Font changes alone never dirty the file. Markdown and text exports contain no Folio metadata.

## 4. Milestones and exit checks

Work in order. A milestone closes when its user workflow and failure cases pass. Keep the sample notes as test fixtures only. A ticked box is built and tested; what is open in F6 says so.

### F1 · One real note, end to end

- [x] Set up a separate Folio project, proposed version `0.1.0-dev`. Pin Zig and zui. Scaffold headless tests, a temporary fixture directory and a native Linux window.
- [x] Open the sample file by path. Use JetBrains Mono, Gruvbox Hard, line numbers, a steady cursor and the approved top and bottom geometry. Render the viewport through zui.
- [x] Implement the first buffer, mouse positioning, wheel and trackpad scroll, `hjkl`, `i`, Escape, Enter, Backspace, undo, `:w` and guarded quit. Use real disk writes only against disposable fixtures during testing.
- [x] **Exit** — edit, undo, save, close and reopen. Verify exact bytes. Simulate short writes, disk full, permission failure and external modification. The original survives every pre-replacement failure. Replay a burst larger than 4 KiB while callbacks are withheld and verify every accepted character arrives exactly once.
- [x] **Review** — show the native window beside the approved reference and report initial latency, idle and memory numbers. Resolve caret placement or typing issues before adding more controls.

### F2 · Comfortable daily editing

- [x] Complete selection, word and line edits, drag selection with autoscroll, double-click word selection, Home/End, Page Up/Down, undo/redo grouping, dirty status and recovery. Include a conventional editing mode with the Vim toggle off.
- [x] Build the Vim subset in §5 as a command parser over the same transaction API. Keep partial commands out of the document. Test count, operator, motion, repeat and cancellation together.
- [x] Implement asynchronous Wayland clipboard ownership and transfer. Keep the internal yank register usable without a clipboard owner. Handle owner loss, oversized paste, stale destinations and cancellation. Reject or confirm a size limit before modifying text. Never truncate a paste.
- [x] **Exit** — replay normal, insert, visual and conventional editing against shared expected bytes, caret, selection, undo and mode. Include US, German, AltGr, Compose, key repeat, focus loss, scaled pointer input, a 1 MiB paste and recovery after a forced exit.

### F3 · Workspace and the approved shell

- [x] Add directory and multi-file opening, a folder picker, tree expansion, nested file creation, tabs, tab close, navigation, session restore and the complete status bar. Opening the same path twice focuses its existing buffer.
- [x] Match the reference with the sidebar open, hidden and under narrow widths. Add focus mode, help, all six themes and four per-file fonts with live preview and cancellation. Keep menus out of document input.
- [x] **Exit** — use two folders containing the same basename, assign different fonts, switch tabs, restart and verify both. Include a dirty tab and a deleted file. Change font while wrapped and confirm the same source character stays selected. Check the theme and font pickers with keyboard alone.

### F4 · Search and tags

- [x] Ctrl+P opens search from any note or reading view. Match relative paths, filenames, text and `#tags`. Rank exact file and tag matches first, then path and content matches. Show paths, line numbers and snippets. Enter jumps to the actual match. Escape restores the original view and focus.
- [x] Start with a path catalog and cancellable streaming text scans. Include open unsaved buffers once in place of their disk contents. Search only the selected root and explicitly opened files. Skip hidden directories and symlink traversal by default. Show skipped or unreadable files. Add a persistent index only if measurements justify its cost.
- [x] Recognize inline tags in Markdown and plain text. Exclude Markdown heading markers, fenced and inline code, escaped hashes and URL fragments. Offer a tag command to insert or select a tag. Tag changes edit visible text and can be undone. Removing a tag from one note leaves other notes alone.
- [x] **Exit** — find a word in an unopened file, two matches in the same file, an unsaved edit and a tag in a different directory. Change the query while results arrive. Rename, remove or edit a hit before opening it. Revalidate its range or rerun the query. A stale result can never jump to an unrelated line.

### F5 · Markdown and reading

- [x] Highlight source and render headings, emphasis, strong text, quotes, lists, task boxes, inline and fenced code, thematic breaks and local links. Treat raw HTML as inert text. Do not load remote content. Plain text always stays literal.
- [x] Preserve a mapping from formatted blocks to source byte ranges. Alt+R should keep the reader near the same passage in both directions. Support selection and copy in reading mode. Resolve relative links from the current file with explicit handling for paths outside the workspace.
- [x] Add keyboard commands for bold, italic, code and task toggles on Markdown selections. Apply reversible source edits. Keep formatting controls out of the permanent toolbar.
- [x] **Exit** — verify nested Markdown, malformed constructs, long code blocks and incomplete fences while typing. Repeatedly enter and leave reading mode without changing a single byte. Opening `first-light.md` from `binsar.md` and returning restores the original position.

### F6 · Performance, packaging and release

- [ ] Finish the measurements in §6. Fix demonstrated bottlenecks, rerun identical inputs and record before/after results. Check visible, idle, minimized and restored windows.
- [ ] *(Done on isolated Mutter and KWin, `zig build test-window`; the real session, a 144 Hz screen and Linux 6.0 are open.)* Test on an isolated compositor and a real KDE session. Include closing with unsaved tabs, resizing, fractional scale, clipboard interoperability and opening paths with spaces and non-ASCII names. Exercise a Linux 6.0.x guest separately for the kernel floor.
- [ ] *(Icon, desktop entry, font notices, README and `--version` are here; installing and associations are open.)* Package one native executable with icon, desktop entry, font notices, documented shortcuts and explicit support limits. Offer Markdown and plain-text associations without taking over defaults. Test install, upgrade and uninstall in a disposable home. Preserve notes and private state on uninstall.
- [ ] **Exit** — repeat the F1 workflow from a clean install. Confirm `folio --version` identifies the app and zui revision. Record working, installed and published versions independently. Obtain approval for the release candidate before installation or publication.

## 5. Keyboard contract

The HTML prototype uses CodeMirror's Vim keymap. The native target is a documented writing subset. Use the prototype to record traces for overlapping commands. Mark unimplemented commands clearly in help.

| Context | Required behavior |
| --- | --- |
| Editing | `i a I A o O`, Escape, `v V`, `x`, `r`, `u`, Ctrl+R, `.`, counts, conventional selection and clipboard shortcuts |
| Motion | `h j k l`, `w b e`, `0 ^ $`, `gg G`, `f F t T`, `;`, `,`, `%`, paragraph jumps, `gj gk` for wrapped rows |
| Operators | `d c y` with motions, doubled line operators, `p P`, inner and around word, quote and bracket objects. Test `2dw`, `d2w`, `ciw`, `ci"`, `dd`, `yy` and `vip`. |
| Find here | `/`, `?`, `n N`, `:noh`. Begin with literal text. Keep workspace search separate. |
| Files | Ctrl+O, Alt+N, Ctrl+S, `:new`, `:w`, `:q`, `:wq`, `:export`, `:bn`, `:bp`. Close a dirty file only after an explicit decision. |
| Workspace | Ctrl+P or `:Files`, Ctrl+B or `:Ex`, Alt+Z or `:Zen`, Alt+R, F1 or `:help` |
| Appearance | Alt+T cycles themes, Shift reverses. `:colo` previews. Alt+J or `:font` opens the current file's font picker. Accept `:font inter`, `:font geist`, `:font ubuntu`, `:font jb`. |

Keep Ctrl+B and Ctrl+P assigned to the approved shell commands in editor modes. Escape first dismisses the frontmost temporary UI, then cancels a pending operator or exits Insert/Visual, then leaves focus or reading mode. Each press performs one action. No mappings, macros, plugin host or full Ex language in the first release.

## 6. How to prove it stays light

These are **proposed targets**, with no Folio measurements yet. Keep separate reports for CPU work, compositor callbacks and presented frames. Use zui's measurement protocol in `NEXT_PLAN.md` §2.

| Workload | Target or decision |
| --- | --- |
| Typical writing | 1080p, warm 100 KiB note. Input or wake to client commit p95 ≤ 2 ms, p99 ≤ 3.5 ms. Measure edits, cursor travel and scrolling separately. |
| Physical 144 Hz | 6.94 ms per refresh. Require presentation feedback on a real 144 Hz KDE display, at most one missed present per 1,000 during continuous motion and p95 input-to-present ≤ two refresh periods. Otherwise record “unmeasured”. |
| Idle | After settling, zero application-driven wakeups, redraws and CPU ticks over 20 s with no external events. Repeat while hidden. Exclude deliberately scheduled recovery work and report it separately. |
| Drawing | No steady allocations for cursor movement or warm viewport redraw. Count edit storage separately. A single caret move invalidates only affected rows and status regions. Verify every partial redraw against a full render. |
| Workspace | At equal viewport sizes, 10,000 tree entries should take ≤ 1.2× the steady drawing time of 100. Document memory and scan time separately. On a warm 10,000-file, 100 MiB synthetic corpus aim for first matching result within 100 ms for a common query. Report no-hit completion and cancellation latency too. |
| Memory | Initial target at 1280×800, 1×, one small file, two buffers warmed, ≤ 20 MiB PSS. Report RSS, PSS, peak, buffer bytes, fonts, caches, undo and search separately. Repeated open/close cycles must plateau. |
| Stress | 10 MiB text, a 1 MiB single line, mixed line endings, accents, missing glyphs, long filenames and a 100,000-line document. Record worst stalls. If a workload exceeds the editable range, offer explicit read-only access without truncation. |

For each run log hardware, kernel, compositor, display refresh, scale, build mode, both commits and fixture seed. Use ReleaseSafe, warm up, then collect three runs of at least 1,000 samples for frame workloads. Report p50/p95/p99 and run spread. Investigate variation above 5%. Test 1×, 1.25×, 1.5× and 2×. Do not treat synthetic frame times as displayed FPS.

### Repeatable checks to create in F1

- Proposed build steps are `zig build`, `zig build test`, `zig build test-window`, `zig build replay` and `zig build bench`. Provide a short `scripts/check.sh` for formatting, Debug and ReleaseSafe tests, deterministic replays and goldens. Run thread checks once workers exist. All five steps and `scripts/check.sh` exist since F1's review round (2026-12-18); goldens and thread checks don't yet.
- Replay scripts contain starting file bytes, ordered actions and expected document bytes, dirty revision, cursor, mode, selection, focused file and scroll anchor. Run at different frame cadences and with skipped frames. Verify identical outcomes.
- Run all destructive and conflict tests against generated fixtures and isolated XDG directories. Use private compositor sessions for automation. No personal documents, clipboard contents, live settings or online media in fixtures.
- Every change reports the exact command run, the failure it catches, remaining gaps and any new zui dependency. A failing case becomes a permanent regression test. Keep approvals for intentional golden changes separate from routine test runs.

## 7. Execution and later decisions

Start with F1 only when implementation is requested. For substantial work keep at most two contributors active. One can own the buffer, persistence and fixtures while the other owns the zui window, input and drawing. Agree first on byte ranges, edit actions, document lifetime and the frame snapshot. One integrator reviews the combined workflow before opening F2. Avoid overlapping edits to the same loop or build file.

After the core editor is useful, revisit these separately.

- **Different fonts within a file.** Keep whole-file preferences for v1. If range-specific fonts are still wanted, prototype private style ranges that follow undo and edits. Test external edits and moving files before choosing a portable format. Never inject hidden markup into plain text.
- **Rich editing beyond Markdown.** Evaluate a selection-only formatting surface against real writing sessions. Protect source round trips and the minimal shell.
- **Scale and language coverage.** Use measured input or rendering failures to prioritize an index, a new buffer representation, shaping, fallback fonts or IME support. Record unsupported cases visibly until solved.

**Ready to start means** the first issue is a real file that can be typed into, safely saved and reopened in a native zui window. Everything else builds on that test.
