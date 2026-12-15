# Fixtures

The sample notes from the approved design, `design/write.html`, as real files. The page keeps
them in its JavaScript (`const initial=[...]`, a list of `[path, text]` pairs); each file here
holds exactly that text, in the same folder tree and under the same names. The prototype called
the root folder `notes`; this folder stands in for it.

They were written by evaluating that array with Node and writing each string as UTF-8, so the
bytes match what the page shows: LF line endings, a final newline, no BOM.

Use them as read-only inputs. Tests that write files work on copies in a temporary folder.
Stress content (CRLF, mixed endings, a BOM, emoji and combining marks, long lines, big files)
is generated inside the tests, not stored here.

| File | Bytes |
| --- | --- |
| journal/binsar.md | 602 |
| journal/first-light.md | 266 |
| journal/monsoon.md | 67 |
| ideas/darkroom.md | 65 |
| ideas/essays.md | 65 |
| drafts/postcard.md | 47 |
| reading.md | 75 |
| todo.md | 82 |
| scratch.txt | 72 |
