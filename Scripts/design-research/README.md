# Reader design experiments

Compare changes to the small menu that appears after selecting text. The local runners try alternatives, discard regressions and test the leaders on other passages. The loop carries the best result into each new round without waiting for votes. It uses isolated test apps and sample books.

A tie keeps the current interface. All commands write into a new output folder. The runners leave the input branch and releases alone. Check for a zero exit code and a `finished` timestamp before using a result. An interrupted run can leave partial evidence.

## Start here

Use a trusted local checkout with the Reader design changes and Node 20 or later. From `Scripts/design-research`, install the viewer dependencies once and run the rule tests. The installations can require a network connection. Mac-only experiments use just Node and the Mac build tools.

```sh
npm ci --prefix ../../apps/mobile
npm ci
npx playwright install chromium webkit
npm test
```

### Run the loop

```sh
node loop.mjs --target both --rounds 3 --trials 7
```

The loop starts at the current Git commit. It creates an independent local clone in `work/`, removes its remote and uses a detached HEAD. It records winning patches as commits there. Each new batch compares against the last winner. A round with no gain ends that search. A gain at the round limit triggers one last measurement from the saved files. A failed run stops the loop. It never pushes, merges or installs Reader.

- Use `--target mac` or `--target viewer` to focus on one surface. The default on macOS is `both`, in that order. Other systems default to `viewer`.
- Choose one to eight rounds per surface. The default is three rounds with seven proposals per batch. The maximum batch is 24 trials with Mac enabled, or 96 with just the viewer. Use `--seed` to set the first viewer batch's seed. It advances by one each round.
- The viewer reuses installed dependencies through a symlink and generates the local PDF and EPUB assets in the clone. Mac batches each build a fresh test host. Allow several gigabytes of scratch space per Mac round.
- Read `loop.json` for the outcome, commits and evidence folders. A successful gain produces one combined `winner.patch` against the starting commit. A completed loop without a patch kept the original design. The per-round results include the measurements and any individual winner.

All commands accept `--repo /path/to/reader` to use a different checkout. The default output goes to a timestamped directory under `runs/`. Pass `--out /path/to/new-folder` for a different destination. An existing folder is never reused. The commands below run a single batch without carrying the winner forward.

## Mac

This runner needs the Mac build tools and the committed application, corpus and verification driver. It uses the current Git commit of the specified checkout. Commit any layout being compared on a local branch first. It works in a fresh local clone under the output directory, with pushing disabled. No JavaScript packages are needed for this part.

```sh
node native.mjs --smoke
node native.mjs --trials 7
```

The reference uses six passages in light and dark appearance. It covers PDF, EPUB and Markdown, including a long argument. For each passage the runner checks the accessibility tree, points at **Note**, enters a sample thought, saves it, verifies the quote and body in the sidecar, highlights the same text in yellow and checks the highlight file. Finally it verifies the book hash and closes the isolated test host.

The search changes horizontal insets, the space after the primary action and the widths of **Note** and **More**. The primary action, text, font and colors stay fixed. The two smallest targets must each grow at least 4% in width across all screens. The menu must fit in its previous width and height so that it can stay in the same margins. A missing, shrunken or crowded control disqualifies a proposal. Two passages screen each candidate. The top two eligible plans repeat on four more passages. The 4% threshold is a design choice. Human performance has not been measured.

Use 0 to 24 trials. The default of zero records only the reference. A later incumbent may have fewer remaining alternatives. Smoke mode uses one passage from each set and cannot produce a winner. `results.json` records the source revision and decisions. The case folders contain images and `cases.jsonl`. The clone in `lab/` retains the disposable builds and verification evidence, which can occupy several gigabytes. If a run is interrupted while a test host is open, use the repository verification driver's `cleanup` command **inside that clone**.

## Mobile book viewer

The trials use the Playwright runtimes, load local sample books and renderer assets, and block external page requests.

```sh
node compare.mjs --smoke
node compare.mjs --base 033f889 --trials 36 --seed 715298
```

With a separate copy of the kit, use the checkout's `apps/mobile` directory as the npm prefix. A local WebKit build can be selected with `READER_WEBKIT`. Omit `--base` when the historical commit is unavailable. For a quick check, pass `--engines chromium` or `--engines webkit`. Only a full two-engine run can produce a winner.

The single-batch runner reads the current mobile working files and checks the embedded viewer against its source before starting. Keep the viewer source fixed for the run. It bundles proposals in memory. When given a comparison commit, it reads that version's viewer shell, Markdown renderer, bridge, help controller and generated viewer script against the same samples and host fixtures. The comparison isolates those parts of the app.

- The search mutates spacing, maximum width and button height around a successful plan. The seed fixes the sequence when measurements and decisions agree. Use 0 to 96 trials. Zero measures the incumbent and any requested baseline.
- A full trial uses 12 Markdown cases on each engine. The top three passing proposals repeat on 28 other cases per engine, including EPUB and PDF. The presets vary the viewport, scale, motion, appearance, position of the selection, related notes and requested action.
- Each saved action must reach the host with the correct passage and location. Other checks cover targets of at least 44 CSS pixels, clipping, overlap with the selection, contrast, visible related notes and return position. A proposal may not add a press or a scroll, shorten a visible preview or change the selected location. See `src/score.mjs` for numerical tolerances.
- Rank the survivors by the fraction of the visible area covered by the menu. When the current layout passes, a reduction of at least **0.25 percentage points** must repeat on both sets. If the incumbent fails a required check, a replacement must still pass every check on both sets.
- `config.json` records the seed, revision, versions and bundle fingerprints. `scenes.json` describes the cases. `cases.jsonl`, `proposals.jsonl`, `pairs.json` when a base is supplied, and `results.json` record the outcomes. Screenshots accompany the reference and confirmation sets.

A viewer patch includes both the TypeScript source and the embedded script. The runner rebuilds the script in a temporary copy with the app's own generator, runs its freshness check and verifies that the generated bundles match the ones tested in both rounds. A candidate also fails if it makes a clipped note or attribution narrower, even when its line count stays the same.

## What the numbers show

These are repeatable engineering tests. The browser exercises the actual renderer and its connection to a local test host. It checks messages, while the Mac runner checks persisted sidecars. Native keyboard behavior, mobile disk writes, live data and reading comprehension are separate questions. The measurements do not establish that a person reads faster or prefers a variant. Reusing the same confirmation scenes also limits what a later run can claim about new conditions.
