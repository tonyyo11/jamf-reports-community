# jamf-cli 1.38.0 `-v` stderr

What `jamf-cli -v` prints to stderr for the argv a collect runs, captured 2026-12-18 with
jamf-cli 1.38.0. One file per command. Stdout was discarded at capture, so no inventory data is
in any file. Test input for `SourceTimingParser`.

| File | Command | Server |
|---|---|---|
| `pro-computers-list.txt` | `pro computers list` (with the app's inventory sections) | NFR, Jamf Pro |
| `pro-report-patch-status.txt` | `pro report patch-status` (a parallel report) | NFR, Jamf Pro |
| `protect-computers-list.txt` | `protect computers list` | NFR, Jamf Protect |
| `security-risk-list.txt` | `--no-input security risk list` | NFR, Jamf Security Cloud |
| `school-devices-list.txt` | `school devices list` | a read-only Jamf School server |

## Scrub

Every host is `example.*`. The patch-status title IDs are replaced by `9001` to `9068`, in order
of first appearance, so the order of the interleaved lines is as captured. Times and sizes are as
measured. Nothing else was edited.

## Capture

Send stderr to a file and stdout to `/dev/null` as separate redirections, then cut the file:

```
jamf-cli -v -p <profile> <argv…> --no-hints --no-version-check >/dev/null 2>raw.txt
head -300 raw.txt > <command>.txt
```

Do not write it as `2>&1 >/dev/null | head -300`. In zsh (`MULTIOS` is on by default) a stdout
redirection plus a pipe sends stdout to both, so the whole result lands in the capture, data
included. The first attempt at this capture did exactly that; its files were deleted unused.

## What the captures show

- A response line is `<-- HTTP/2.0 200 OK (184ms)`. Jamf Pro, Jamf School and Jamf Security Cloud
  answer chunked, so the size comes on the next line, `    [resp body 73.3 KB, 228ms total]`.
  Jamf Protect announces its length, so its size is on the `<--` line (`(475ms, resp 5.0 KB)`)
  and it has no body line.
- Jamf Protect has one call, `POST /app`, with `(req 1.5 KB)` on the request line. Its path
  names nothing about the query.
- Jamf Security Cloud pages with `pageSize`; Jamf Pro uses `page-size`; Jamf School's first
  call has no query.
- Two lines in these files are not `-v` lines: a progress event,
  `{"event":"page_fetch","fetched":5,"total":5}`, and `Fetching summaries for 68 patch titles...`.
  A parser must not treat them as calls.
- `pro-report-patch-status.txt` shows the interleaving: request lines come in clusters of one to
  three before their response lines, and a response line carries no URL.

## Not captured

No capture holds a retried call (`, retrying in`, `(retry N, waited D)`, `attempt N/M`), a throttle
wait (`--- waited`), a body `read, not drained`, a request framed `(N bytes)` or `(chunked)`, or a
Classic `JSSResource` path. Tests of those shapes use lines written from jamf-cli's v1.38.0
format strings and say so in the test.
