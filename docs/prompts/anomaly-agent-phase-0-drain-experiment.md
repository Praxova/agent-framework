# Anomaly Agent — Phase 0: Drain Experiment on Horizon Logs

## Context

Friday-night de-risking spike. Goal is to verify that Drain3 produces sensible
templates when run against real Horizon Connection Broker logs from my lab.
This is a 1-2 hour experiment, not a production component. If Drain doesn't
work cleanly on Horizon logs, the whole weekend plan needs revisiting before
I write any more code.

This is throwaway exploratory code. Do not over-engineer. Do not integrate
with Praxova. Do not write tests. The deliverable is *understanding*, not
infrastructure.

## Repository location

```
/home/alton/Documents/lucid-it-agent/experiments/drain-horizon/
```

Create this directory. Do not modify anything outside it. The `experiments/`
top-level dir is appropriate for this kind of throwaway work — if it doesn't
exist, create it and add `experiments/*/` to `.gitignore` (we don't want
spike artifacts polluting commits).

## What to build

A single Python script: `experiment.py`. One file. No package structure.

The script should:

1. Take a path to a Horizon log file as a CLI arg
2. Stream-read it line by line (do not load the whole file into memory)
3. Feed each line to a Drain3 TemplateMiner instance
4. After processing, print a report:
   - Total lines processed
   - Total unique templates discovered
   - Top 20 most-frequent templates with their match counts
   - 10 random rare templates (count == 1 or 2) — these are the "would
     have flagged as novel" candidates
   - The cluster size distribution (histogram)
5. Persist the Drain state to `drain_state.bin` so I can re-run incrementally

Use the official `drain3` package from PyPI. Use `FilePersistence` for the
state file. Use the default `INI` config (don't tune yet — we're verifying
the out-of-box behavior).

Add a second mode flag `--inspect-template <id>`: prints the template
string and 5 example log lines that matched it. Useful for spot-checking
that templates are sensible.

## requirements.txt

Just `drain3`. Pin to the latest stable version. Note in the README that
this is throwaway and dependency hygiene doesn't matter.

## README.md

Three sections, total length under one page:

1. **Purpose** — what this experiment proves or disproves
2. **Run** — exact commands: venv setup, install, run on a sample log,
   inspect a template
3. **What 'good' looks like** — clear criteria for whether to proceed to
   Phase 1 vs. stop and rethink:
   - Templates should clearly correspond to recognizable Horizon event
     types (auth events, broker events, pool events, agent comms)
   - Variable extraction should be sensible (timestamps, GUIDs, usernames
     stripped to wildcards; the meaningful event shape preserved)
   - Total templates should be in the hundreds, not the tens of thousands
     (if it's the latter, Drain's masking config needs tuning before Phase 1)
   - Re-running on the same log should produce the same templates
     (determinism check)

## Out of scope

- No FastAPI, no HTTP receiver, no agent integration
- No persistence beyond the Drain state file
- No tests
- No DenStream, no CTSM, no novelty detection logic
- No Praxova plumbing of any kind
- No clever data structures, just lists and dicts
- No CLI framework — argparse or even sys.argv is fine

## Acceptance criteria

After running the experiment with a real Horizon CB log:

1. The script produces the report described above
2. I can read the top-20 templates and recognize them as Horizon events
3. I can inspect any template by ID and see its example matches
4. Re-running produces stable results (same templates)

If those four are true, Phase 1 is unblocked. If not, the README's "what
'good' looks like" section guides me on what to investigate.

## When done

Print:

1. The exact command sequence to set up and run the experiment
2. What kind of output I should expect on a typical Horizon CB log
3. Any defaults you'd recommend tuning if the first run looks noisy
