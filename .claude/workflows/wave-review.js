export const meta = {
  name: 'wave-review',
  description: 'Review a wave: reviewer on every task, security-reviewer and visual-reviewer where flagged; returns ledger lines',
  whenToUse: 'Started by the /wave-review skill with review packages already written; not for implementers or fix rounds that need follow-up messages',
  phases: [
    { title: 'Review', detail: 'reviewer per task, plus security-reviewer and visual-reviewer where the task is flagged' },
    { title: 'Disprove', detail: 'only with args.disprove: one fresh reviewer per review tries to knock down each MUST-FIX and SHOULD-FIX' },
  ],
}

// args: { tasks: [{ id, package, report?, security?, visual?, kind? }] }
//   package: path from the review-package skill; report: the implementer's report file
//   visual: folder of PNGs the controller rendered for a task that adds or changes a screen
//   kind: 'review' (default) or 're-review'; decides the ledger line's verb
// args.disprove: true adds a second pass that tries to refute each MUST-FIX and SHOULD-FIX. It costs
//   one more seat per review that has any, so it is off by default; run it for one wave and compare
//   the controller's rejections with and without it.
const tasks = (args && args.tasks) || []
const disprove = Boolean(args && args.disprove)
if (!tasks.length) throw new Error('wave-review: args.tasks is empty; pass [{id, package, security}]')
for (const t of tasks) {
  if (!t.id || !t.package) throw new Error(`wave-review: task ${JSON.stringify(t)} needs id and package`)
  if (t.visual !== undefined && typeof t.visual !== 'string') {
    throw new Error(`wave-review: task ${t.id} visual must be the path of the folder of rendered PNGs`)
  }
}

const FINDINGS = {
  type: 'object',
  properties: {
    verdict: { type: 'string', enum: ['Approved', 'Needs fixes'] },
    findings: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          tag: { type: 'string', enum: ['MUST-FIX', 'SHOULD-FIX', 'CONSIDER'] },
          checklist: { type: 'integer', description: 'review-checklist.md class number, 0 if none' },
          file: { type: 'string' },
          line: { type: 'integer' },
          defect: { type: 'string' },
          recommendation: { type: 'string' },
          hypothesis: { type: 'boolean', description: 'true if not confirmed' },
        },
        required: ['tag', 'file', 'defect', 'recommendation'],
      },
    },
    ran: { type: 'string', description: 'what you ran or read' },
    residual: { type: 'string', description: 'residual risk, or "no blocking issues"' },
  },
  required: ['verdict', 'findings', 'ran', 'residual'],
}

const seats = tasks.flatMap(t =>
  [{ t, reviewer: 'reviewer' }]
    .concat(t.security ? [{ t, reviewer: 'security-reviewer' }] : [])
    .concat(t.visual ? [{ t, reviewer: 'visual-reviewer' }] : []))
const seatCount = name => seats.filter(s => s.reviewer === name).length
log(`${tasks.length} tasks, ${seats.length} review seats ` +
  `(${seatCount('security-reviewer')} security, ${seatCount('visual-reviewer')} visual)`)

phase('Review')
const results = await parallel(seats.map(({ t, reviewer }) => () =>
  agent(
    `Review task ${t.id}. The diff, commit list and stat are in ${t.package}; read that file first.` +
      (t.report ? ` The implementer's report is ${t.report}.` : '') +
      (reviewer === 'visual-reviewer' ? ` The rendered screens are the PNGs in ${t.visual}; read each one.` : '') +
      ` Run docs/superpowers/review-checklist.md over the diff and put the class number on each finding.` +
      ` For each new or changed function, name the test that calls it across its real boundary;` +
      ` a unit test of the function alone does not count.` +
      ` Return every finding; the controller rules on them.`,
    { label: `${reviewer} ${t.id}`, phase: 'Review', agentType: reviewer, schema: FINDINGS })
    .then(r => ({ t, reviewer, r }))))

// A seat that died returns null from agent(); it is listed, never counted as Approved.
// Results come back as copies, so seats match by id and reviewer, not object identity.
const count = (fs, tag) => fs.filter(f => f.tag === tag).length
const done = results.filter(x => x && x.r)
const uncovered = seats
  .filter(s => !done.some(d => d.t.id === s.t.id && d.reviewer === s.reviewer))
  .map(s => `${s.t.id} (${s.reviewer})`)
if (uncovered.length) log(`Not covered: ${uncovered.join(', ')}`)

// Per-class counts let the checklist learn from its misses: class 0 is a finding no class covers.
const classCounts = fs => {
  const by = {}
  for (const f of fs) by[f.checklist || 0] = (by[f.checklist || 0] || 0) + 1
  const named = Object.keys(by).filter(k => k !== '0').sort((a, b) => a - b).map(k => `${k}:${by[k]}`)
  return (named.length ? `classes ${named.join(' ')}` : 'classes none') +
    (by[0] ? `; unclassed ${by[0]}` : '')
}

// The disprove pass never removes a finding; it attaches a verdict the controller rules on.
const DISPROOFS = {
  type: 'object',
  properties: {
    verdicts: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          index: { type: 'integer', description: 'position of the finding in the list given, from 0' },
          verdict: { type: 'string', enum: ['stands', 'disproved'] },
          evidence: { type: 'string', description: 'the command run or the lines read that decide it; a reproduction when it stands' },
        },
        required: ['index', 'verdict', 'evidence'],
      },
    },
  },
  required: ['verdicts'],
}
const blocking = f => f.tag === 'MUST-FIX' || f.tag === 'SHOULD-FIX'
const disproofs = {}
if (disprove) {
  phase('Disprove')
  const targets = done.filter(d => d.r.findings.some(blocking))
  const verdicts = await parallel(targets.map(d => () => {
    const list = d.r.findings.filter(blocking)
    return agent(
      `Another reviewer made these findings on task ${d.t.id}; the diff is in ${d.t.package}. ` +
        `Try to prove each one wrong: read the code at the cited line, run the grep or the filtered ` +
        `test that would show it, check whether a caller or a guard already handles it. A finding ` +
        `stands only if you reproduce or confirm the defect yourself; say what you ran. ` +
        `Do not review anything else.\n${JSON.stringify(list.map((f, index) => ({ index, ...f })))}`,
      { label: `disprove ${d.reviewer} ${d.t.id}`, phase: 'Disprove', agentType: 'reviewer', schema: DISPROOFS })
      .then(r => ({ d, list, r }))
  }))
  for (const x of verdicts) {
    if (!x || !x.r) continue
    x.r.verdicts.forEach(v => {
      const f = x.list[v.index]
      if (f) f.disproof = { verdict: v.verdict, evidence: v.evidence }
    })
    disproofs[`${x.d.t.id} (${x.d.reviewer})`] = x.r.verdicts.filter(v => v.verdict === 'disproved').length
  }
}

return {
  ledger: done.map(({ t, reviewer, r }) => {
    const key = `${t.id} (${reviewer})`
    return `Task ${t.id} ${t.kind === 're-review' ? 're-review' : 'review'} (${reviewer}): ${r.verdict}; ` +
      `MUST-FIX ${count(r.findings, 'MUST-FIX')}; SHOULD-FIX ${count(r.findings, 'SHOULD-FIX')}; ` +
      `CONSIDER ${count(r.findings, 'CONSIDER')}; ${classCounts(r.findings)}` +
      (key in disproofs ? `; disproved ${disproofs[key]} (controller rules)` : '')
  }),
  reviews: done.map(({ t, reviewer, r }) => ({ task: t.id, reviewer, ...r })),
  uncovered,
}
