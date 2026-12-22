# Review loop outcome cases

Changes where the project's own review seats missed something that an outside reviewer or the gate
then found. Each range holds the miss and not its fix, so the seats can be run on it again.

To use it: a change to the review seats or their prompts is checked by rerunning the seats on these
ranges and counting how many of the findings they now report. Add a case whenever an outside
reviewer's Major finding or a gate failure shows a miss.

A class is a row of [`review-checklist.md`](../review-checklist.md): "none" when no row covers it,
"held" while the item is not fixed.

| Range (`git diff base..head`) | Finding | Class | Found by | Our seats |
|---|---|---|---|---|
| `87e115475133ddfdcb9f066b5d8c54eec45fb6d4..b881e11eb2a75817f29fdc9091c68a2d5487e040` | First of two items in how a shared workspace's pinned settings are honoured; held until fixed. | held | outside reviewer | missed |
| `87e115475133ddfdcb9f066b5d8c54eec45fb6d4..b881e11eb2a75817f29fdc9091c68a2d5487e040` | Second of the two; held until fixed. | held | outside reviewer | missed |
| `a909f320e6edb1db7cbede38440a9e204aab3086..894021586e6420d11d33843cdd9d62343c358eba` | A test fixture writes one date in local time and the other in UTC, so the test fails on a Mac more than three hours east of UTC. | none | outside reviewer | missed |
| `ba413bd2fce1f7e54be918f3630e49ec6bcb60ea..2caac4a11dbaa6bfdb475f5cb68956b079c205b0` | A test that counts the registered subcommands was not updated when a subcommand was added. | none | gate | missed |
| `14ab1ff94ddec4c6bf878f816b47bbf73f00d583..e14b3a0e6bf601b19689f9eac9f53d6bfb2f7899` | The change made a test of the same area out of date: it still listed a saved `null` as an empty scan. | none | gate | missed |
| `6a19a5b3398a4e80a37f92e8e93988c6e1d45f5c..0559ef2f9d48f00562d866b31b81cd77554c38b7` | A cancelled-sort test blocked the main actor before its task had surely started, and failed once in a full run. | none | gate | missed |
