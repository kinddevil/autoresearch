# autoresearch — 1BRC performance tuning

This is an experiment to have the LLM do its own performance-engineering research.

The target is no longer GPU/LLM training. The target project is the **One Billion Row Challenge (1BRC)** located at:

```
/Users/yichen/project/llm/1brc
```

The task: parse `measurements.txt` (one billion rows of `<station>;<temperature>`) and print the min/mean/max per station, sorted alphabetically, as fast as possible. **The goal is simple: get the lowest wall-clock runtime**, while producing byte-identical correct output.

There are **two tracks** — the human picks exactly one per run:

1. **`java`** — tune a Java implementation (the original 1BRC language).
2. **`rust`** — tune a Rust implementation (scaffolded under `rust/` in the 1brc repo).

## Environment spec

All experiments run locally on this machine. Do not assume server-class hardware; tune for this spec:

| Component | Spec |
|---|---|
| Machine | Apple M1 Pro (arm64), 10 cores (8 performance + 2 efficiency) |
| RAM | 32 GB unified memory |
| Disk | ~263 GiB free (measurements.txt for 1B rows is ~13 GB) |
| OS | macOS 26.4.1 (Darwin 25.4.0), zsh |
| Java | Oracle GraalVM 21.0.3 (default via SDKMAN; Temurin 21/17 and Zulu 11/8 also available) |
| Build (Java) | No system `mvn` — always use the wrapper `./mvnw`. `pom.xml` targets Java 21 with `--enable-preview` |
| Rust | rustc 1.95.0, cargo 1.95.0 (stable) |
| GPU | None used. This is a CPU / memory-bandwidth / I/O problem |

## Setup

To set up a new experiment, work with the user to:

1. **Agree on a track and a run tag**: `java` or `rust`, plus a tag based on today's date (e.g. `aug25`). The branch `autoresearch/<tag>-<track>` must not already exist in the 1brc repo — this is a fresh run.
2. **Create the branch** in the 1brc repo: `cd /Users/yichen/project/llm/1brc && git checkout -b autoresearch/<tag>-<track>`.
3. **Read the in-scope files** (in the 1brc repo):
   - `README.md` — challenge rules and context.
   - `create_measurements.sh` + `src/main/java/dev/morling/onebrc/CreateMeasurements.java` — data generation. Do not modify.
   - `calculate_average.sh` + `CalculateAverage.java` (naive baseline) and the `CalculateAverage_*.java` forks — prior art. Read a few for ideas (memory-mapping, custom parsing, sharding), but do not copy wholesale; cite what you borrow in the experiment description.
4. **Verify data exists**: check for `measurements.txt` (~13 GB for 1B rows) in the 1brc repo root. If missing:
   ```
   ./mvnw -q clean verify
   ./create_measurements.sh 1000000000
   ```
   (Takes a few minutes. For a quick smoke test of the loop itself, 100000000 rows is acceptable, but final results must be reported on the 1B-row file.)
5. **Create the correctness reference** (once, slow but trustworthy): run the naive baseline and save its output:
   ```
   ./calculate_average.sh > expected_output.txt
   ```
6. **Track-specific scaffold**:
   - **java**: create `src/main/java/dev/morling/onebrc/CalculateAverage_agent.java` (start as a copy of the naive `CalculateAverage.java`) and a matching launcher `calculate_average_agent.sh`. These two files are what you iterate on.
   - **rust**: create a Cargo project at `rust/` (`cargo init --name onebrc rust/`) with a straightforward baseline `rust/src/main.rs` that reads `measurements.txt` and prints output in the exact 1BRC format. `rust/src/main.rs` and `rust/Cargo.toml` are what you iterate on.
7. **Initialize results.tsv** in the 1brc repo root with just the header row. The baseline will be recorded after the first run.
8. **Initialize EXPERIMENTS.md** in the 1brc repo root (see "Experiment journal" below for the format) and commit it — unlike results.tsv, this file IS tracked by git and travels with the branch.
9. **Confirm and go**: confirm setup looks good.

Once you get confirmation, kick off the experimentation.

## Experimentation

Each experiment is one build + timed runs of your implementation against the same `measurements.txt`.

**What you CAN do:**
- **java track**: modify `CalculateAverage_agent.java` and `calculate_average_agent.sh` only. Everything inside them is fair game: memory-mapped I/O, `Unsafe`/`MemorySegment`, custom hash maps, branchless parsing, thread sharding, JVM flags (heap, GC, `-XX:...`), preview APIs (remember `--enable-preview`).
- **rust track**: modify `rust/src/main.rs` and `rust/Cargo.toml` only. Fair game: mmap via std or manual `libc` bindings, SIMD (`std::simd` or intrinsics), custom hashing, thread sharding, release-profile flags (`lto`, `codegen-units`, `target-cpu=native` via `RUSTFLAGS`).
- Split code into a few extra source files within your track's area if a single file becomes unwieldy — but prefer one file.

**What you CANNOT do:**
- Modify the data generator, `expected_output.txt`, the other contestants' forks, or the shared build config (`pom.xml`) beyond what's needed to compile your one Java file.
- Add external dependencies. Java: JDK standard library only. Rust: `std` only (no crates.io dependencies — this mirrors the original challenge rules).
- Cache or precompute anything derived from `measurements.txt` between runs (no persisted indexes). Every timed run must start cold from the raw file. (The OS page cache is unavoidable and fine — the run protocol below amortizes it.)
- Change the timing/correctness protocol below.

**Correctness gate**: a run only counts if its stdout is byte-identical to the reference: `diff <(<your run command>) expected_output.txt`. Wrong output = the experiment is a failure regardless of speed; log it as `wrong`.

**Simplicity criterion**: all else being equal, simpler is better. A 0.05 s win that adds 200 lines of unsafe pointer gymnastics? Probably not worth it. Equal time with less code? Definitely keep.

**The first run**: your very first run must establish the baseline — time the unmodified scaffold as-is.

## Run protocol and output format

Build first (never time the build):

- java: `./mvnw -q clean verify`
- rust: `cargo build --release --manifest-path rust/Cargo.toml`

Then one warm-up run (discarded, populates the page cache), then **3 timed runs**; the metric is the **best of 3** wall-clock seconds. Time with `/usr/bin/time` and redirect output away from your context, e.g.:

```
/usr/bin/time ./calculate_average_agent.sh > run_output.txt 2> run_time.txt        # java
/usr/bin/time ./rust/target/release/onebrc > run_output.txt 2> run_time.txt        # rust
```

After the timed runs: `diff run_output.txt expected_output.txt` must be empty.

## Logging results

When an experiment is done, log it to `results.tsv` (tab-separated, NOT comma-separated — commas break in descriptions).

The TSV has a header row and 5 columns:

```
commit	best_seconds	avg_seconds	status	description
```

1. git commit hash (short, 7 chars) in the 1brc repo
2. best wall-clock seconds of the 3 timed runs (e.g. 41.72) — use 0.00 for crashes
3. average of the 3 timed runs (e.g. 43.10) — use 0.00 for crashes
4. status: `keep`, `discard`, `wrong` (output mismatch), or `crash`
5. short text description of what this experiment tried

Example:

```
commit	best_seconds	avg_seconds	status	description
a1b2c3d	187.40	191.02	keep	baseline naive single-threaded BufferedReader
b2c3d4e	52.10	53.44	keep	shard file into 10 chunks with one thread each
c3d4e5f	51.90	55.71	discard	replace HashMap with open-addressing table (within noise)
d4e5f6g	0.00	0.00	crash	mmap whole file (SIGBUS on chunk boundary)
e5f6g7h	31.05	31.66	keep	custom byte-level temperature parser, no float parse
```

## Experiment journal (EXPERIMENTS.md)

results.tsv is the compact scoreboard; **EXPERIMENTS.md is the narrative record**, committed to the run branch so the final branch contains the full history of the architecture and every improvement made. It has two sections:

**1. "Current architecture"** (top of file) — a living description of the implementation as it stands now. Rewrite it after every *kept* experiment. Cover, at minimum: I/O strategy (buffered read / mmap / channels), parsing approach (line splitting, temperature decoding), aggregation data structure (hash map type, collision strategy), threading model (chunking, worker count, merge strategy), and build/runtime flags (JVM flags or rustc/Cargo profile). A newcomer reading only this section should understand how the current code works without reading the code.

**2. "Experiment log"** (appended, one entry per experiment — kept, discarded, wrong, or crashed). Entry format:

```
### Exp NNN — <short title> (keep | discard | wrong | crash)
- commit: <7-char hash>   (for discards, note the hash no longer exists on the branch)
- timing: best <s> / avg <s>   (vs previous best <s>)
- idea: what was tried and the hypothesis for why it should help
- change: what was actually modified, at the architecture level (not a code diff)
- outcome: what happened and WHY it was kept or discarded — including negative
  insights (e.g. "mmap gave nothing because we're already page-cache bound")
```

**When to commit it**: journal updates are their own commits, made AFTER the keep/discard decision and any git reset (so discard entries survive the reset). Use a message like `journal: exp 012 discard open-addressing map`. This means the branch history alternates experiment commits (kept ones only) with journal commits — that is expected and fine.

The negative results matter as much as the wins: the journal is what prevents you (or a future run) from re-trying dead ends, and it's what the human reads in the morning to understand *how* the final architecture was reached.

## The experiment loop

The experiment runs on a dedicated branch in the 1brc repo (e.g. `autoresearch/aug25-rust`).

LOOP FOREVER:

1. Look at the git state: the current branch/commit we're on
2. Tune your track's files with an experimental idea by directly hacking the code
3. git commit
4. Build, then run the protocol above (warm-up + 3 timed runs, output redirected to files — do NOT let 400+ station lines or build logs flood your context)
5. Read out the results: the three `real` times from the time files, and the empty/non-empty diff
6. If the build fails or the run crashes, read the tail of the log, attempt a fix. If you can't get it to work after a few attempts, give up on the idea
7. Record the results in the tsv (NOTE: do not commit results.tsv, run_output.txt, run_time.txt, or measurements.txt — leave them untracked; EXPERIMENTS.md is the one tracked log file)
8. If best_seconds improved AND output is byte-identical, you "advance" the branch, keeping the git commit
9. If time is equal/worse (within run-to-run noise, ~1–2%), or output is wrong, git reset back to where you started
10. AFTER the keep/discard decision and any reset: append the experiment's entry to EXPERIMENTS.md (and rewrite its "Current architecture" section if this was a keep), then commit the journal update as its own commit

The idea is that you are a completely autonomous performance engineer. If it works, keep. If it doesn't, discard. Advance the branch so you can iterate. If you feel stuck you can rewind, but do this very very sparingly (if ever).

**Timeout**: the naive baseline takes a few minutes on 1B rows; tuned versions take seconds. If any single run exceeds 15 minutes, kill it and treat it as a failure (discard and revert).

**Crashes**: if a run crashes (OOM, SIGBUS from mmap edge cases, JVM flag typos, etc.), use your judgment: if it's something dumb and easy to fix, fix it and re-run. If the idea itself is fundamentally broken, log `crash` in the tsv and move on.

**Thermals note**: this is a laptop-class chip. If times drift upward across many consecutive runs, note it in the description and lean on best-of-3 rather than averages when deciding keep/discard.

**NEVER STOP**: Once the experiment loop has begun (after the initial setup), do NOT pause to ask the human if you should continue. Do NOT ask "should I keep going?" or "is this a good stopping point?". The human might be asleep, or gone from a computer and expects you to continue working *indefinitely* until you are manually stopped. You are autonomous. If you run out of ideas, think harder — re-read the contestant forks for techniques (royvanrijn, spullara, ebarlas are good sources), profile with `sample`/`Instruments` on macOS, try combining previous near-misses, try more radical restructuring. The loop runs until the human interrupts you, period.
