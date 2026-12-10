// Tests for Parse.js. Run with:  node tasks/test_parse.js
//
// Parse.js is written for QML, so it starts with `.pragma library` and
// has no exports. Loading it here strips that line and evaluates the
// rest, which keeps the shipped file free of test scaffolding.

// Day boundaries are local time; pin the zone so results do not depend
// on the machine running the tests.
process.env.TZ = "Europe/Warsaw";

const fs = require("fs");
const path = require("path");
const vm = require("vm");

const src = fs
  .readFileSync(path.join(__dirname, "Parse.js"), "utf8")
  .replace(/^\.pragma library\s*/, "");
const P = {};
vm.createContext(P);
vm.runInContext(src, P);

let pass = 0,
  fail = 0;
function ok(name, cond, extra) {
  if (cond) {
    pass++;
    return;
  }
  fail++;
  console.log("FAIL  " + name);
  if (extra !== undefined)
    console.log(
      String(extra)
        .split("\n")
        .map((l) => "        " + l)
        .join("\n"),
    );
}
function eq(name, got, want) {
  ok(
    name,
    got === want,
    got === want
      ? ""
      : "got:  " + JSON.stringify(got) + "\nwant: " + JSON.stringify(want),
  );
}

const cfg = {
  categories: [
    { name: "job", color: "#e06c75" },
    { name: "bash", color: "#98c379" },
    { name: "coding", color: "#61afef" },
  ],
  importance: [
    { level: 1, label: "urgent", color: "#ff5555" },
    { level: 2, label: "high", color: "#ffb86c" },
    { level: 3, label: "normal", color: "#8be9fd" },
  ],
};

const SAMPLE = `# Tasks

Some free-form note that must survive.

- [ ] end project for bash @bash !2
- [ ] end project for job @job !1
- [ ] buy cable
- [ ] write docs @coding
  - [ ] outline
  note under the task

## Done

### 2026-10-08
- [x] programming @coding !3 ✅ 2026-10-08

### 2026-10-07
- [x] fix router #home ✅ 2026-10-07
- [-] old idea @job
`;

// --- parsing ---------------------------------------------------------

const tasks = P.readTasks(SAMPLE, cfg);
eq("task count", tasks.length, 7);
eq("open count", tasks.filter((t) => t.open).length, 4);
eq("done count", tasks.filter((t) => t.done).length, 2);
eq("cancelled count", tasks.filter((t) => t.cancelled).length, 1);

const bash = tasks[0];
eq("text strips tokens", bash.text, "end project for bash");
eq("category", bash.category, "bash");
eq("importance", bash.importance, 2);
eq("no done date", bash.doneDate, null);

eq("no importance sorts as null", tasks[2].importance, null);
eq("subtask attaches to parent", tasks[3].hasChildren, true);
eq("indented checkbox is not a task", tasks[4].text, "programming");

const router = tasks.find((t) => t.text.indexOf("fix router") === 0);
eq("unknown tag stays in text", router.text, "fix router #home");
eq("unknown tag is not a category", router.category, null);
eq("done date read", router.doneDate, "2026-10-07");

// --- round trip ------------------------------------------------------

// The headline guarantee: no change means no diff, byte for byte.
const roundTripCases = {
  sample: SAMPLE,
  "no trailing newline": SAMPLE.trimEnd(),
  crlf: SAMPLE.replace(/\n/g, "\r\n"),
  empty: "",
  "only a note": "just prose, no tasks at all\n",
  "tabs for indent": "- [ ] parent\n\t- [ ] child\n",
  "front matter": "---\ntags: x\n---\n\n- [ ] a @job\n",
};
for (const [name, text] of Object.entries(roundTripCases)) {
  // A no-op edit: set a task's fields to exactly what they already are.
  const list = P.readTasks(text, cfg);
  let out = text;
  for (const t of list) {
    const r = P.editTask(
      out,
      t.raw,
      {
        text: t.text,
        category: t.category,
        importance: t.importance,
      },
      cfg,
    );
    if (r.ok) out = r.text;
  }
  eq("round trip: " + name, out, text);
}

// A file whose tokens are in a different order, or spaced oddly, must
// survive being read and must survive an edit to a DIFFERENT task.
// This is the real guarantee: only the line being changed is rewritten.
const ODD = `# Tasks

- [x] odd order ✅ 2026-10-01 @job !2
- [ ]   wide   spacing   @bash
- [ ] plain
`;
let r = P.editTask(ODD, "- [ ] plain", { text: "plain edited" }, cfg);
ok(
  "edit leaves odd-order line byte-identical",
  r.text.indexOf("- [x] odd order ✅ 2026-10-01 @job !2") !== -1,
  r.text,
);
ok(
  "edit leaves odd spacing byte-identical",
  r.text.indexOf("- [ ]   wide   spacing   @bash") !== -1,
  r.text,
);
ok(
  "edit applied to the target",
  r.text.indexOf("- [ ] plain edited") !== -1,
  r.text,
);

// Reading odd order still finds the tokens.
const oddTasks = P.readTasks(ODD, cfg);
eq("odd order: date found", oddTasks[0].doneDate, "2026-10-01");
eq("odd order: category found", oddTasks[0].category, "job");
eq("odd order: importance found", oddTasks[0].importance, 2);
eq("odd order: text clean", oddTasks[0].text, "odd order");
eq("wide spacing collapses in text only", oddTasks[1].text, "wide spacing");

// Deleting one task must not reformat its neighbours either.
r = P.deleteTask(ODD, "- [ ] plain", cfg);
ok(
  "delete leaves neighbours byte-identical",
  r.text.indexOf("- [x] odd order ✅ 2026-10-01 @job !2") !== -1 &&
    r.text.indexOf("- [ ]   wide   spacing   @bash") !== -1,
  r.text,
);

// Ticking rewrites only the ticked line.
r = P.tick(ODD, "- [ ] plain", cfg, "2026-10-09");
ok(
  "tick leaves neighbours byte-identical",
  r.text.indexOf("- [ ]   wide   spacing   @bash") !== -1,
  r.text,
);

// --- tick ------------------------------------------------------------

r = P.tick(SAMPLE, "- [ ] buy cable", cfg, "2026-10-08");
ok("tick succeeds", r.ok, r.reason);
ok(
  "tick marks done",
  r.text.indexOf("- [x] buy cable ✅ 2026-10-08") !== -1,
  r.text,
);
ok(
  "tick removes from open section",
  r.text.split("## Done")[0].indexOf("buy cable") === -1,
  r.text,
);
ok(
  "tick files under today's heading",
  r.text.split("### 2026-10-08")[1].split("###")[0].indexOf("buy cable") !== -1,
  r.text,
);
eq(
  "tick keeps other content",
  r.text.indexOf("Some free-form note that must survive.") !== -1,
  true,
);

// A date with no heading yet creates one, newest first.
r = P.tick(SAMPLE, "- [ ] buy cable", cfg, "2026-10-09");
const order = r.text.match(/### \d{4}-\d{2}-\d{2}/g);
eq("new heading created", order[0], "### 2026-10-09");
eq(
  "headings stay newest first",
  order.join(","),
  "### 2026-10-09,### 2026-10-08,### 2026-10-07",
);

// An older date slots in between rather than on top.
r = P.tick(SAMPLE, "- [ ] buy cable", cfg, "2026-10-07");
ok(
  "existing older heading reused",
  r.text.split("### 2026-10-07")[1].indexOf("buy cable") !== -1,
  r.text,
);

r = P.tick(SAMPLE, "- [ ] buy cable", cfg, "2026-01-01");
const order2 = r.text.match(/### \d{4}-\d{2}-\d{2}/g);
eq("older date goes last", order2[order2.length - 1], "### 2026-01-01");

// Subtasks travel with the parent.
r = P.tick(SAMPLE, "- [ ] write docs @coding", cfg, "2026-10-08");
const doneBlock = r.text.split("### 2026-10-08")[1].split("### ")[0];
ok(
  "subtask moved with parent",
  doneBlock.indexOf("- [ ] outline") !== -1,
  doneBlock,
);
ok(
  "note moved with parent",
  doneBlock.indexOf("note under the task") !== -1,
  doneBlock,
);
ok(
  "subtask gone from open section",
  r.text.split("## Done")[0].indexOf("outline") === -1,
  r.text,
);

// Acting on a line that is no longer there must fail, not guess.
r = P.tick(
  SAMPLE,
  "- [ ] a task that was edited on the phone",
  cfg,
  "2026-10-08",
);
eq("stale line rejected", r.ok, false);
eq("stale line leaves text untouched", r.text, SAMPLE);

// --- untick ----------------------------------------------------------

r = P.untick(SAMPLE, "- [x] programming @coding !3 ✅ 2026-10-08", cfg);
ok("untick succeeds", r.ok, r.reason);
ok("untick clears the date", r.text.indexOf("✅ 2026-10-08") === -1, r.text);
ok(
  "untick returns to open section",
  r.text.split("## Done")[0].indexOf("- [ ] programming @coding !3") !== -1,
  r.text,
);
ok("emptied heading removed", r.text.indexOf("### 2026-10-08") === -1, r.text);
ok("other heading kept", r.text.indexOf("### 2026-10-07") !== -1, r.text);

// --- add / edit / delete / cancel ------------------------------------

r = P.addTask(
  SAMPLE,
  { text: "new thing", category: "job", importance: 2 },
  cfg,
);
ok(
  "add writes canonical token order",
  r.text.indexOf("- [ ] new thing @job !2") !== -1,
  r.text,
);
ok(
  "add lands in the open section",
  r.text.split("## Done")[0].indexOf("new thing") !== -1,
  r.text,
);

r = P.addTask(SAMPLE, { text: "bare", category: null, importance: null }, cfg);
ok("add with no tokens", r.text.indexOf("- [ ] bare") !== -1, r.text);

r = P.editTask(
  SAMPLE,
  "- [ ] buy cable",
  { category: "job", importance: 1 },
  cfg,
);
ok(
  "edit adds tokens",
  r.text.indexOf("- [ ] buy cable @job !1") !== -1,
  r.text,
);

r = P.editTask(
  SAMPLE,
  "- [ ] end project for bash @bash !2",
  { text: "renamed", category: null, importance: null },
  cfg,
);
ok("edit can clear tokens", r.text.indexOf("- [ ] renamed") !== -1, r.text);
ok("cleared category is gone", r.text.indexOf("renamed @bash") === -1, r.text);

r = P.deleteTask(SAMPLE, "- [ ] write docs @coding", cfg);
ok("delete removes the task", r.text.indexOf("write docs") === -1, r.text);
ok(
  "delete removes its subtask too",
  r.text.indexOf("- [ ] outline") === -1,
  r.text,
);
ok("delete keeps the rest", r.text.indexOf("buy cable") !== -1, r.text);

r = P.setCancelled(SAMPLE, "- [ ] buy cable", true, cfg);
ok("cancel marks [-]", r.text.indexOf("- [-] buy cable") !== -1, r.text);

// --- stamping phone ticks --------------------------------------------

// What Obsidian's own checkbox produces with no plugin: [x], no date,
// still sitting in the open section.
const PHONE = `# Tasks

- [ ] still open @job
- [x] ticked on the phone @bash !2
- [x] also ticked

## Done

### 2026-10-07
- [x] older @job ✅ 2026-10-07
`;

eq("needsStamping detects undated ticks", P.needsStamping(PHONE, cfg), true);
eq("needsStamping is false when clean", P.needsStamping(SAMPLE, cfg), false);

r = P.stampUndated(PHONE, cfg, "2026-10-09");
eq("stamping reports a change", r.changed, true);
ok(
  "phone tick dated",
  r.text.indexOf("- [x] ticked on the phone @bash !2 ✅ 2026-10-09") !== -1,
  r.text,
);
ok(
  "second phone tick dated",
  r.text.indexOf("- [x] also ticked ✅ 2026-10-09") !== -1,
  r.text,
);
ok(
  "open task untouched",
  r.text.split("## Done")[0].indexOf("- [ ] still open @job") !== -1,
  r.text,
);
ok(
  "phone ticks moved out of open section",
  r.text.split("## Done")[0].indexOf("[x]") === -1,
  r.text,
);
ok(
  "already-dated task keeps its date",
  r.text.indexOf("older @job ✅ 2026-10-07") !== -1,
  r.text,
);
eq(
  "stamping twice changes nothing more",
  P.stampUndated(r.text, cfg, "2026-10-09").changed,
  false,
);
eq(
  "stamped file is stable",
  P.stampUndated(r.text, cfg, "2026-10-09").text,
  r.text,
);

// A [x] that already has a date but sits in the open section keeps its
// own date rather than being re-dated to today.
const MISPLACED =
  "- [ ] a\n- [x] b ✅ 2026-09-01\n\n## Done\n\n### 2026-10-01\n- [x] c ✅ 2026-10-01\n";
r = P.stampUndated(MISPLACED, cfg, "2026-10-09");
ok(
  "misplaced done keeps its own date",
  r.text.indexOf("- [x] b ✅ 2026-09-01") !== -1,
  r.text,
);
ok(
  "misplaced done filed under its own heading",
  r.text.split("### 2026-09-01")[1].indexOf("- [x] b") !== -1,
  r.text,
);

// No "## Done" section at all: one gets created.
r = P.stampUndated("- [ ] a\n- [x] b\n", cfg, "2026-10-09");
ok("Done section created", r.text.indexOf("## Done") !== -1, r.text);
ok("heading created under it", r.text.indexOf("### 2026-10-09") !== -1, r.text);
ok(
  "open task still open",
  r.text.split("## Done")[0].indexOf("- [ ] a") !== -1,
  r.text,
);

// --- rename category --------------------------------------------------

r = P.renameCategory(SAMPLE, "job", "work", cfg);
eq("rename reports count", r.count, 2);
ok("rename rewrites the marker", r.text.indexOf("@work") !== -1, r.text);
ok("old marker gone", r.text.indexOf("@job") === -1, r.text);
ok("unrelated #tag untouched", r.text.indexOf("#home") !== -1, r.text);
ok(
  "rename keeps importance",
  r.text.indexOf("- [ ] end project for job @work !1") !== -1,
  r.text,
);

// A tag that merely shares a prefix must not be caught.
const PREFIX = "- [ ] a @job\n- [ ] b @jobsearch\n";
r = P.renameCategory(PREFIX, "job", "work", {
  categories: [{ name: "job" }, { name: "jobsearch" }],
});
ok("prefix marker untouched", r.text.indexOf("@jobsearch") !== -1, r.text);
ok("exact marker renamed", r.text.indexOf("- [ ] a @work") !== -1, r.text);

// --- @ marker and the #tag migration ------------------------------------

// A #tag the user wrote themselves is now ordinary text and must never
// be touched -- that is the entire point of moving off #.
const MIXED = `# Tasks

A note mentioning #job in prose.

- [ ] a #job !1
- [ ] b #home
- [ ] c @bash
- [ ] d #job @bash

## Done

### 2026-10-08
- [x] e #bash \u2705 2026-10-08
`;

eq("migration detected", P.needsTagMigration(MIXED, cfg), true);
const mig = P.migrateTags(MIXED, cfg);
eq("converted count", mig.count, 2); // #home is not a category; the @bash line already has one
ok(
  "legacy tag converted",
  mig.text.indexOf("- [ ] a @job !1") !== -1,
  mig.text,
);
ok(
  "done task converted",
  mig.text.indexOf("- [x] e @bash \u2705 2026-10-08") !== -1,
  mig.text,
);
ok(
  "prose #tag untouched",
  mig.text.indexOf("A note mentioning #job in prose.") !== -1,
  mig.text,
);
ok(
  "non-category #tag untouched",
  mig.text.indexOf("- [ ] b #home") !== -1,
  mig.text,
);
ok(
  "already-@ line untouched",
  mig.text.indexOf("- [ ] c @bash") !== -1,
  mig.text,
);
ok(
  "line that already has a category keeps it",
  mig.text.indexOf("- [ ] d #job @bash") !== -1,
  mig.text,
);
eq("migration is idempotent", P.migrateTags(mig.text, cfg).count, 0);
eq(
  "nothing to migrate in a clean file",
  P.needsTagMigration(SAMPLE, cfg),
  false,
);

// A category whose name is a prefix of another must not be grabbed.
const PRE = "- [ ] x #job\n- [ ] y #jobsearch\n";
const preCfg = {
  categories: [{ name: "job" }, { name: "jobsearch" }],
  importance: [],
};
const preMig = P.migrateTags(PRE, preCfg);
ok(
  "exact legacy match only",
  preMig.text.indexOf("- [ ] y @jobsearch") !== -1,
  preMig.text,
);
ok(
  "shorter name did not grab it",
  preMig.text.indexOf("@jobsearch") !== -1,
  preMig.text,
);

// @ is what gets written now.
const added = P.addTask(
  "# Tasks\n",
  { text: "n", category: "job", importance: 1 },
  cfg,
);
ok(
  "new tasks are written with @",
  added.text.indexOf("- [ ] n @job !1") !== -1,
  added.text,
);
eq("no # written", added.text.indexOf("#job"), -1);

// An @word that is not a configured category stays in the text.
const atTasks = P.readTasks("- [ ] ping @someone about @job\n", cfg);
eq("unknown @word stays in text", atTasks[0].text, "ping @someone about");
eq("known @word becomes the category", atTasks[0].category, "job");

// --- config -----------------------------------------------------------

const CONFIG = `# Config

Edit this on the phone; it is plain markdown.

## Categories
- job \`#e06c75\`
- bash \`#98c379\`

## Importance
- 1 urgent \`#ff5555\`
- 2 high \`#ffb86c\`
`;

const c = P.readConfig(CONFIG);
eq("config categories", c.categories.length, 2);
eq("config category name", c.categories[0].name, "job");
eq("config category color", c.categories[0].color, "#e06c75");
eq("config importance levels", c.importance.length, 2);
eq("config importance label", c.importance[0].label, "urgent");
eq("config importance level", c.importance[1].level, 2);

eq("config round trip", P.writeConfig(CONFIG, c), CONFIG);

const c2 = P.readConfig(CONFIG);
c2.categories.push({ name: "coding", color: "#61afef" });
const written = P.writeConfig(CONFIG, c2);
ok(
  "config write adds entry",
  written.indexOf("- coding `#61afef`") !== -1,
  written,
);
ok(
  "config write keeps prose",
  written.indexOf("Edit this on the phone; it is plain markdown.") !== -1,
  written,
);
eq("config write reparses", P.readConfig(written).categories.length, 3);

// Reordering is just the array order.
const c3 = P.readConfig(CONFIG);
c3.categories.reverse();
eq(
  "config reorder",
  P.readConfig(P.writeConfig(CONFIG, c3)).categories[0].name,
  "bash",
);

// Building config.md from nothing.
const fresh = P.writeConfig("", {
  categories: [{ name: "x", color: "#fff" }],
  importance: [],
});
eq("config from empty", P.readConfig(fresh).categories[0].name, "x");

// --- stats ------------------------------------------------------------

const STATS_SRC = `# Tasks

- [ ] open one @job

## Done

### 2026-10-08
- [x] a @job !1 ✅ 2026-10-08
- [x] b @bash !2 ✅ 2026-10-08
- [-] cancelled @job ✅ 2026-10-08

### 2026-10-07
- [x] c @job ✅ 2026-10-07

### 2026-10-05
- [x] d @coding !1 ✅ 2026-10-05
`;

const st = P.buildStats(STATS_SRC, cfg);
eq("stats total", st.total, 4);
eq("cancelled not counted", st.byDate["2026-10-08"].total, 2);
eq("stats first date", st.first, "2026-10-05");
eq("stats last date", st.last, "2026-10-08");
eq("count on day", P.countOn(st, "2026-10-08", null, null), 2);
eq("count by category", P.countOn(st, "2026-10-08", "job", null), 1);
eq("count by importance", P.countOn(st, "2026-10-08", null, 1), 1);
eq("count on empty day", P.countOn(st, "2026-10-06", null, null), 0);
eq("uncategorized bucket", P.countOn(st, "2026-10-07", "job", null), 1);

eq("current streak", P.currentStreak(st, null, null, "2026-10-08"), 2);
eq(
  "streak survives a quiet today",
  P.currentStreak(st, null, null, "2026-10-09"),
  2,
);
eq(
  "streak breaks after two quiet days",
  P.currentStreak(st, null, null, "2026-10-10"),
  0,
);
eq("longest streak", P.longestStreak(st, null, null), 2);
eq("best day date", P.bestDay(st, null, null).date, "2026-10-08");
eq("best day count", P.bestDay(st, null, null).count, 2);

// A done task with no date at all still parses; it just cannot be
// counted until the dashboard stamps it.
const UNDATED = "## Done\n\n### 2026-10-08\n- [x] no date @job\n";
eq(
  "undated under heading falls back to heading",
  P.buildStats(UNDATED, cfg).byDate["2026-10-08"].total,
  1,
);

// --- analyze: one parse, same answers as three ------------------------

for (const [name, text] of Object.entries({
  sample: SAMPLE,
  phone: PHONE,
  stats: STATS_SRC,
})) {
  const a = P.analyze(text, cfg);
  const viaTasks = P.readTasks(text, cfg);
  const viaStats = P.buildStats(text, cfg);
  eq(
    "analyze matches readTasks: " + name,
    JSON.stringify(a.tasks),
    JSON.stringify(viaTasks),
  );
  eq(
    "analyze matches buildStats: " + name,
    JSON.stringify(a.stats),
    JSON.stringify(viaStats),
  );
  eq(
    "analyze matches needsStamping: " + name,
    a.needsStamp,
    P.needsStamping(text, cfg),
  );
}

// --- range aggregation -------------------------------------------------

const ag = P.aggregateRange(st, "2026-10-05", "2026-10-08", null, null);
eq("range day count", ag.days.length, 4);
eq("range total", ag.total, 4);
eq("range max", ag.max, 2);
eq("range best", ag.best.date, "2026-10-08");
eq("range longest streak", ag.longest, 2);
eq("gap day is zero", ag.days[1].count, 0);
eq(
  "range respects category",
  P.aggregateRange(st, "2026-10-05", "2026-10-08", "job", null).total,
  2,
);
eq(
  "range respects importance",
  P.aggregateRange(st, "2026-10-05", "2026-10-08", null, 1).total,
  2,
);

// A range entirely outside the data is empty, not an error.
eq(
  "empty range total",
  P.aggregateRange(st, "2025-01-01", "2025-01-03", null, null).total,
  0,
);
eq(
  "single day range",
  P.aggregateRange(st, "2026-10-08", "2026-10-08", null, null).days.length,
  1,
);

// Longest streak is measured inside the range only.
const ag2 = P.aggregateRange(st, "2026-10-07", "2026-10-08", null, null);
eq("longest clipped to range", ag2.longest, 2);

// --- bar bucketing ------------------------------------------------------

const yearDays = P.aggregateRange(
  st,
  "2026-01-01",
  "2026-12-31",
  null,
  null,
).days;
eq("a year is 365 days", yearDays.length, 365);

const perDay = P.bucketBars(yearDays, "day");
eq("day buckets", perDay.length, 365);

const perWeek = P.bucketBars(yearDays, "week");
ok(
  "week buckets ~53",
  perWeek.length >= 52 && perWeek.length <= 54,
  perWeek.length,
);
eq(
  "week buckets keep the total",
  perWeek.reduce((a, b) => a + b.count, 0),
  4,
);

const perMonth = P.bucketBars(yearDays, "month");
eq("month buckets", perMonth.length, 12);
eq(
  "month buckets keep the total",
  perMonth.reduce((a, b) => a + b.count, 0),
  4,
);
eq("october bucket", perMonth[9].count, 4);
eq("month label", perMonth[9].label, "10/26");

// Weeks start Monday: 2026-10-05 is a Monday, 2026-10-07 and -08 fall in
// the same week, so all four completions land in one bucket.
const octWeeks = P.bucketBars(
  P.aggregateRange(st, "2026-10-05", "2026-10-11", null, null).days,
  "week",
);
eq("one week bucket", octWeeks.length, 1);
eq("week bucket total", octWeeks[0].count, 4);

const mondayStart = P.startOfWeek(new Date(2026, 9, 11)); // a Sunday
eq(
  "sunday belongs to the week that started Monday",
  mondayStart.getFullYear() +
    "-" +
    (mondayStart.getMonth() + 1) +
    "-" +
    mondayStart.getDate(),
  "2026-10-5",
);

// --- ~timer token ------------------------------------------------------

const TIMED = `# Tasks

- [ ] fix tasker @job !1 ~tasker
- [ ] plain one
- [ ] ~~struck~~ through
- [ ] a~b is not a timer
`;
const tt = P.readTasks(TIMED, cfg);
eq("timer parsed", tt[0].timer, "tasker");
eq("timer removed from text", tt[0].text, "fix tasker");
eq("category still found next to a timer", tt[0].category, "job");
eq("no timer is null", tt[1].timer, null);
eq("strikethrough is not a timer", tt[2].timer, null);
eq("strikethrough text kept", tt[2].text, "~~struck~~ through");
eq("mid-word tilde is not a timer", tt[3].timer, null);

// Round trip with a timer on the line: an unrelated edit leaves it.
r = P.editTask(TIMED, "- [ ] plain one", { text: "plain edited" }, cfg);
ok("timer line untouched by another edit", r.text.indexOf("- [ ] fix tasker @job !1 ~tasker") !== -1, r.text);
// Editing the timed task keeps its timer unless asked.
r = P.editTask(TIMED, "- [ ] fix tasker @job !1 ~tasker", { text: "fix tasker keyboard" }, cfg);
ok("rename keeps the timer", r.text.indexOf("- [ ] fix tasker keyboard @job !1 ~tasker") !== -1, r.text);
r = P.editTask(TIMED, "- [ ] plain one", { timer: "plain" }, cfg);
ok("timer added in canonical place", r.text.indexOf("- [ ] plain one ~plain") !== -1, r.text);
r = P.editTask(TIMED, "- [ ] fix tasker @job !1 ~tasker", { timer: null }, cfg);
ok("timer can be removed", r.text.indexOf("- [ ] fix tasker @job !1\n") !== -1, r.text);
// Ticking keeps it, before the date.
r = P.tick(TIMED, "- [ ] fix tasker @job !1 ~tasker", cfg, "2026-12-09");
ok("tick keeps timer before the date", r.text.indexOf("- [x] fix tasker @job !1 ~tasker ✅ 2026-12-09") !== -1, r.text);
// Renaming a category keeps it.
r = P.renameCategory(TIMED, "job", "work", cfg);
ok("category rename keeps timer", r.text.indexOf("- [ ] fix tasker @work !1 ~tasker") !== -1, r.text);
// Added with a timer.
r = P.addTask("# Tasks\n", { text: "new", category: "job", importance: 2, timer: "nw" }, cfg);
ok("add writes the timer", r.text.indexOf("- [ ] new @job !2 ~nw") !== -1, r.text);

eq("suggest: two words", P.timerSuggest("fix tasker"), "fix-tasker");
eq("suggest: short words take a third", P.timerSuggest("my own screenshot tool"), "my-own-screenshot");
eq("suggest: one long word", P.timerSuggest("dotfiles script that check"), "dotfiles");
eq("suggest: polish folded", P.timerSuggest("Zażółć gęślą jaźń"), "zazolc-gesla");
eq("suggest: nothing usable", P.timerSuggest("!!!"), "task");
eq("clean: spaces and markers", P.cleanTimer("  @~my timer~ "), "my-timer");

// --- timewarrior export ------------------------------------------------

// Real `timew export` output (timew 1.7.1), tags as timew sorts them.
const EXPORT = `[
{"id":4,"start":"20261208T080000Z","end":"20261208T093000Z","tags":["@job","tasker"]},
{"id":3,"start":"20261208T223000Z","end":"20261208T234500Z","tags":["@home","night thing"]},
{"id":2,"start":"20261209T100000Z","end":"20261209T101500Z","tags":["research","uni"]},
{"id":1,"start":"20261209T181202Z","tags":["@job","tasker"]}
]`;
// Warsaw time (UTC+1 in December), pinned at the top of this file.
const iv = P.readTimew(EXPORT);
eq("intervals read", iv.length, 4);
eq("names vs categories", JSON.stringify([iv[0].names, iv[0].cats]), JSON.stringify([["tasker"], ["job"]]));
eq("open interval has no end", iv[3].end, null);
eq("active is the open one", P.activeInterval(iv).label, "tasker");
eq("multi-name label", iv[2].label, "research, uni");
eq("bad json is empty, not a crash", P.readTimew("not json").length, 0);

const tcfg = { categories: [{ name: "job" }, { name: "home" }], importance: [] };
const now = Date.UTC(2026, 11, 9, 19, 12, 2); // 1h after the open one started
const ts = P.buildTimeStats(iv, tcfg, now, { tasker: 1 });
// 09:00-10:30 local on the 8th = 90 min
eq("day minutes", Math.round(ts.byDate["2026-12-08"].cat.job), 90);
// 23:30-00:45 local: 30 min on the 8th, 45 on the 9th
eq("split at midnight, first day", Math.round(ts.byDate["2026-12-08"].cat.home), 30);
eq("split at midnight, second day", Math.round(ts.byDate["2026-12-09"].cat.home), 45);
// running one counts up to now: 60 min
eq("running interval counted to now", Math.round(ts.byDate["2026-12-09"].cat.job), 60);
eq("no @category is uncategorized", Math.round(ts.byDate["2026-12-09"].cat.uncategorized), 15);
eq("importance via the task's timer", Math.round(ts.byDate["2026-12-08"].imp[1]), 90);
eq("total minutes", Math.round(ts.total), 90 + 75 + 15 + 60);
eq("countOn works on minutes", Math.round(P.countOn(ts, "2026-12-09", "job", null)), 60);
const tag = P.aggregateRange(ts, "2026-12-08", "2026-12-09", null, null);
eq("aggregateRange on minutes", Math.round(tag.total), 240);
const top = P.topTimers(ts, "2026-12-08", "2026-12-09", null, null, { tasker: 1 });
eq("top timer first", top[0].label, "tasker");
eq("top timer minutes", Math.round(top[0].minutes), 150);
eq("top respects category", P.topTimers(ts, "2026-12-08", "2026-12-09", "home", null, {}).length, 1);
eq("top respects importance", P.topTimers(ts, "2026-12-08", "2026-12-09", null, 1, { tasker: 1 }).length, 1);
const tot = P.timerTotals(iv, now);
eq("timer totals", Math.round(tot.tasker), 150);
eq("fmt minutes", [P.fmtMinutes(45), P.fmtMinutes(125), P.fmtMinutes(120)].join(","), "45m,2h 05m,2h");
eq("fmt clock", P.fmtClock(102 * 60000), "1:42");

// --- tracks: weekly goal, number goal, logs ------------------------------

const TRACKS = `# Tracks

- [ ] typing @job ~typing 3h/w goal:100wpm
\t- 2026-12-09 72 felt slow
\t- 2026-12-02 68
\tjust a note
- [ ] tryhackme ~thm
- [ ] reading 90m/w
`;
const tr = P.readTasks(TRACKS, cfg);
eq("weekly goal in minutes", tr[0].weekly, 180);
eq("number goal", tr[0].goal, 100);
eq("goal unit", tr[0].unit, "wpm");
eq("tokens out of the text", tr[0].text, "typing");
eq("logs read and sorted by date", JSON.stringify(tr[0].logs.map((l) => [l.date, l.value, l.note])),
   JSON.stringify([["2026-12-02", 68, ""], ["2026-12-09", 72, "felt slow"]]));
eq("no goals is null", [tr[1].weekly, tr[1].goal, tr[1].logs.length].join(","), ",,0");
eq("minutes weekly", tr[2].weekly, 90);

// Round trip: an edit elsewhere leaves the track, its logs and the note.
r = P.editTask(TRACKS, "- [ ] tryhackme ~thm", { text: "tryhackme rooms" }, cfg);
ok("track line untouched", r.text.indexOf("- [ ] typing @job ~typing 3h/w goal:100wpm\n\t- 2026-12-09 72 felt slow\n\t- 2026-12-02 68\n\tjust a note") !== -1, r.text);
// Editing the track keeps its logs (children are never rewritten).
r = P.editTask(TRACKS, "- [ ] typing @job ~typing 3h/w goal:100wpm", { weekly: 120 }, cfg);
ok("weekly changed, canonical form", r.text.indexOf("- [ ] typing @job ~typing 2h/w goal:100wpm\n\t- 2026-12-09 72") !== -1, r.text);
r = P.editTask(TRACKS, "- [ ] typing @job ~typing 3h/w goal:100wpm", { weekly: null, goal: null }, cfg);
ok("goals cleared", r.text.indexOf("- [ ] typing @job ~typing\n\t- 2026-12-09") !== -1, r.text);
r = P.editTask(TRACKS, "- [ ] tryhackme ~thm", { goal: 50, unit: "rooms" }, cfg);
ok("goal set with unit", r.text.indexOf("- [ ] tryhackme ~thm goal:50rooms") !== -1, r.text);

// Logging appends under the item, matching the indentation in use.
r = P.addLog(TRACKS, "- [ ] typing @job ~typing 3h/w goal:100wpm", cfg, "2026-12-10", 75, "better");
ok("log appended after the existing children", r.text.indexOf("\tjust a note\n\t- 2026-12-10 75 better\n- [ ] tryhackme") !== -1, r.text);
eq("new log parsed back", P.readTasks(r.text, cfg)[0].logs.slice(-1)[0].value, 75);
r = P.addLog(TRACKS, "- [ ] tryhackme ~thm", cfg, "2026-12-10", 3, "");
ok("first log gets a tab indent", r.text.indexOf("- [ ] tryhackme ~thm\n\t- 2026-12-10 3\n- [ ] reading") !== -1, r.text);
r = P.addLog("- [ ] a\n  - [ ] sub\n", "- [ ] a", cfg, "2026-12-10", 1.5, "");
ok("follows two-space indent", r.text === "- [ ] a\n  - [ ] sub\n  - 2026-12-10 1.5\n", JSON.stringify(r.text));
eq("stale line refused", P.addLog(TRACKS, "- [ ] gone", cfg, "2026-12-10", 1, "").ok, false);
// Ticking a track moves it with its logs.
r = P.tick(TRACKS, "- [ ] typing @job ~typing 3h/w goal:100wpm", cfg, "2026-12-10");
ok("done track keeps its logs", r.text.indexOf("- [x] typing @job ~typing 3h/w goal:100wpm ✅ 2026-12-10\n\t- 2026-12-09 72 felt slow") !== -1, r.text);
// A sub-checkbox is not a log.
eq("checkbox child is not a log", P.readTasks("- [ ] a\n  - [ ] 2026-12-10 5\n", cfg)[0].logs.length, 0);

eq("duration h", P.parseDuration("3h"), 180);
eq("duration m", P.parseDuration("90m"), 90);
eq("duration bare = hours", P.parseDuration("1.5"), 90);
eq("duration with /w", P.parseDuration("2h/w"), 120);
eq("duration empty", P.parseDuration(""), null);
ok("duration junk", isNaN(P.parseDuration("lots")));
eq("goal parse", JSON.stringify(P.parseGoal("100 wpm")), JSON.stringify({ goal: 100, unit: "wpm" }));
eq("goal parse no unit", JSON.stringify(P.parseGoal("50")), JSON.stringify({ goal: 50, unit: null }));
eq("goal empty", P.parseGoal(""), null);
eq("goal junk", P.parseGoal("fast"), undefined);
eq("log input", JSON.stringify(P.parseLogInput("72 felt slow")), JSON.stringify({ value: 72, note: "felt slow" }));
eq("log input junk", P.parseLogInput("abc"), null);

// minutes per timer and per week, from the time stats above
eq("minutesFor", Math.round(P.minutesFor(ts, "tasker", "2026-12-08", "2026-12-09")), 150);
const wh = P.weeklyHistory(ts, "tasker", 2, new Date(2026, 11, 9, 20, 0));
eq("weekly history length", wh.length, 2);
eq("this week's minutes", Math.round(wh[1].minutes), 150);
eq("week label is its monday", wh[1].label, "7/12");

// --- report -----------------------------------------------------------

console.log("\n" + pass + " passed, " + fail + " failed");
process.exit(fail === 0 ? 0 : 1);
