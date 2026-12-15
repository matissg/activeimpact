# Paired workflow evaluation

This opt-in protocol compares three workflows on matched coding tasks:

1. `baseline`: no repository agent instructions or automatic hooks.
2. `agents_only`: the pinned `AGENTS.md` guidance, with hooks disabled.
3. `guidance_with_hooks`: that same guidance plus the pinned automatic hooks.

It defines a repeatable study and an offline summarizer. It does not run an
agent or collect prompts. No live evaluation or savings claim has been made.

## Fair comparison protocol

1. Choose at least two tasks and their acceptance-check IDs before starting. Pin one clean
   starting commit for the study. Keep the task text and acceptance checks in
   local private files; only short opaque IDs go in the metrics file.
2. For every task and condition, create a fresh isolated worktree from that
   commit and a fresh agent session. Run the same task and the same immutable
   acceptance checks. Conditions differ only in the repository guidance and
   hooks named above. Pin the model, effort, context profile and allowed tools.
3. Choose a seed and at least two repetitions. Randomize all three conditions
   within each task and repetition, and record their positions as `order`:

   ```ruby
   conditions = %w[baseline agents_only guidance_with_hooks]
   random = Random.new(seed)
   task_ids.sort.each do |task_id|
     repetitions.times do |replicate|
       conditions.shuffle(random: random).each_with_index do |condition, index|
         schedule << [task_id, replicate + 1, condition, index + 1]
       end
     end
   end
   ```

   Save the seed and schedule with the private evaluation records. Randomizing
   within each matched block reduces order effects; repetitions expose run
   variation. Run each generated row in order and do not reorder the conditions
   within a task/repetition block.
4. Record only task and acceptance IDs, condition, replicate, status, measured
   counts, elapsed seconds and provider-reported token counts. `interventions`
   counts manual operator interventions or corrections; automatically generated
   guidance and hook actions belong to their assigned condition. `retries`
   counts restarts after a failed or timed-out attempt. Measure elapsed time
   from task exposure to the final acceptance check with a monotonic clock.
5. Use `status: "passed"`, `"failed"` or `"timeout"`. Failed and timed-out runs
   stay in pass-rate denominators. Record `assessed_behavior` as the acceptance
   IDs actually checked and `missed_behavior` as the unmet IDs among them. Use
   matching `null` values when behavior evidence is unavailable. An empty array
   means no IDs in that field; a passed run must assess every acceptance ID and
   miss none. A timeout may record a partial assessed set.
6. Use JSON `null` for unavailable measurements and numeric `0` only for an
   observed zero. `input_tokens` includes cached input; record cached tokens
   separately as its subset. The summarizer never adds cached tokens to input.
7. Do not retain prompts, completions, tool transcripts, repository diffs or
   task prose in the evaluation file. Keep task text, transcripts and all
   private metrics outside the public repository. Use opaque IDs that reveal no
   customer content. Only publish summaries generated from permitted synthetic
   or otherwise approved public fixtures.

An explicit budget and user approval are required before any paid trial. Without
that authorization, prepare the protocol and test it only with synthetic data.

## Metrics file and summarizer

The input is one JSON object with `schema_version: 1`, `data_class` set to
`synthetic` or `private_local`, pinned `protocol` metadata and `tasks`. Each task
contains one opaque ID, its acceptance IDs and all condition runs. Its revision
and acceptance checks are stored once, so every paired condition uses the same
starting state and checks. Each replicate must contain exactly one run for each
condition with randomized positions 1 through 3. Unknown fields are rejected;
the schema has no prompt or transcript field.

Run the labeled synthetic fixture offline:

```sh
bundle exec ruby benchmark/evaluation.rb benchmark/evaluation/fixtures/synthetic.json
```

For a private study, place the metrics-only input outside the checkout and keep
the output there too:

```sh
bundle exec ruby benchmark/evaluation.rb /private/path/metrics.json \
  > /private/path/summary.json
```

The report shows each condition's passed, failed and timed-out counts; a
behavioral gate; completed, assessed, missed and unassessed behavior checks;
observed and missing measurements; and per-task paired outcomes. Any failed or
timed-out run, missed check or unassessed check makes that condition's gate
`failed`, even if its time or token delta is lower. Completed checks are assessed
checks that were not missed. Paired comparisons report the number of tasks and run pairs,
the task-weighted mean delta (`condition - baseline`), standard deviation,
standard error and a reproducible 95% percentile bootstrap interval over tasks.
Intervals are descriptive uncertainty for these tasks, not a significance test
or a guarantee about future work. A smaller time or token delta beside a failed
behavioral check remains a failed outcome.

The report uses opaque task ordinals and omits the private starting revision for
`private_local` data. It does not anonymize derived outcomes: keep private
summaries private. The committed fixture and its output are explicitly
synthetic. Never describe them as measured agent savings or quality results.
