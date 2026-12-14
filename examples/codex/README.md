# Codex session and turn adapters

Version 1 targets [local Codex command hooks](https://developers.openai.com/codex/hooks/)
on macOS and Linux, including CLI and desktop clients that support project
hooks. Codex loads project hooks only from trusted project layers. Review and
trust each command in Codex before using it. Windows command configuration and
cloud orchestration are not covered by this example.

## Install

1. Install ActiveImpact in the project's Gemfile and run `bundle install`.
2. Copy the five hook scripts and their shared Bundler setup helper from the
   installed gem. The hooks use the exact filenames referenced by `hooks.json`:

   ```sh
   gem_root="$(bundle exec ruby -e 'print Gem::Specification.find_by_name("activeimpact").full_gem_path')"
   mkdir -p .codex/hooks
   cp "$gem_root/examples/codex/v1/activeimpact_codex_bundle_setup_v1.rb" .codex/hooks/
   cp "$gem_root/examples/codex/v1/activeimpact_session_start_v1.rb" .codex/hooks/
   cp "$gem_root/examples/codex/v1/activeimpact_task_start_v1.rb" .codex/hooks/
   cp "$gem_root/examples/codex/v1/activeimpact_permission_request_v1.rb" .codex/hooks/
   cp "$gem_root/examples/codex/v1/activeimpact_stop_v1.rb" .codex/hooks/
   cp "$gem_root/examples/codex/v1/activeimpact_interrupt_v1.rb" .codex/hooks/
   ```

   Keep the scripts inside the trusted project. These names replace the earlier
   unprefixed names (`session_start.rb`, `task_start.rb`, `permission_request.rb`,
   `stop.rb`, and `interrupt.rb`); remove those old copies when upgrading. The
   hooks resolve ActiveImpact through the project bundle from the Git root.
3. If `.codex/hooks.json` already exists, merge only the `SessionStart` entry
   for session context. For one-retry correction, also merge
   `UserPromptSubmit`, `PermissionRequest`, `Stop`, and `Interrupt` for
   one-retry correction.
   Preserve all existing events and handlers. If the file does not exist, create
   it from the example and remove any event you do not enable.
4. Open `/hooks` in the Codex CLI, or Review hooks in the desktop app, and
   review the exact project commands.

The SessionStart command sets `ACTIVEIMPACT_CODEX_SESSION_HOOKS=1`. The
UserPromptSubmit, PermissionRequest, Stop, and Interrupt commands set
`ACTIVEIMPACT_CODEX_STOP_HOOKS=1`,
`ACTIVEIMPACT_CODEX_STOP_SCOPE=implementation`, and
`ACTIVEIMPACT_CODEX_STOP_HOOK_VERSION=1`. Adding these project handlers is the
explicit opt-in; use them only for implementation work in a trusted project.
The Stop adapter acts only in `acceptEdits` permission mode. It is quiet in
plan, default, and unsupported modes. It never reads the prompt or assistant
message to infer task scope or authorization.

## Session context

- `startup`, `clear`, and `fork` capture the resolved base, worktree identity,
  and effective `.activeimpact.yml` policy digest once for the session.
- `resume` and `compact` recover that original record. They never replace it
  with a later dirty tree. Only validated pending actions from that record can
  be returned as bounded `SessionStart` context.
- State is stored under the operating system temporary directory in a
  worktree- and session-specific path. Directories use mode `0700`; state files
  use mode `0600`; session identifiers are hashed. State expires after 12 hours.
- Startup reads Git metadata, project policy and verification inputs. It does
  not run tests, boot Rails, call the network, or modify project or user config.
- Missing ActiveImpact, Git errors, incomplete fingerprints, or unavailable,
  corrupt, or expired state produce a fixed fallback message. The hook exits
  successfully so session startup continues.

## One correction per implementation turn

- `UserPromptSubmit` records a baseline keyed by the Codex session and turn. It
  does not inspect the prompt. A dirty starting worktree, unknown hook version,
  incomplete fingerprint, or missing scope disables correction for that turn.
- The bounded context includes the base and a private receipt path. During the
  turn, run:

  ```sh
  # Replace both values with those provided in the hook context.
  base_ref='<base from hook context>'
  receipt_path='<private receipt path from hook context>'
  activeimpact verify --impact --base "$base_ref" --trusted-policy --receipt "$receipt_path"
  ```

  Keep those options and the captured base for the retry. After a continuation,
  the fixed reason gives a fresh receipt path for the one correction run.
- `Stop` checks the current diff, ActiveImpact review, and matching O2 receipt.
  It asks for one correction only for a current `size_growth` finding or a
  current failing receipt. Missing, stale, malformed, conflicting, or
  incomplete evidence never counts as success or as a confirmed blocker.
- The per-turn attempt is an atomic create-once record. Concurrent or repeated
  Stop events cannot create a second continuation. On a repeated or changed
  failure, one fixed handoff message is emitted and the event is then quiet.
- `Interrupt` records an atomic per-turn cancellation marker. A later Stop event
  for that turn remains quiet, even if a continuation was already requested.
- `PermissionRequest` records an atomic per-turn marker before Codex shows its
  normal approval prompt. It returns no decision and never reads or stores tool
  arguments or approval text. A later Stop for that turn stays quiet. Corrupt or
  unavailable marker state also prevents continuation. Permission decisions
  remain with Codex.

## Validation scope

Offline RSpec covers SessionStart, task scope, compaction, cancellation,
approval-request suppression, exact hook JSON, clean/failing/corrected/repeated
outcomes, corrupt and missing evidence, concurrent events, and the files inside
the built gem. Run the exact-input replay with
`bundle exec rspec spec/activeimpact/integration/codex/stop_spec.rb`. Session
startup on the ActiveImpact checkout previously measured one warmup plus five
in-process runs at a 0.2468-second median and 0.3688-second maximum. This
measures adapters in-process, not the Codex client or UI. Hook trust, live
CLI/desktop behavior, Windows commands, and cloud orchestration were not tested
live.

## Verify and uninstall

Start a new Codex session in the trusted project. SessionStart state preserves
its base and identity across resume or compaction. Each authorized
implementation turn gets separate task state; no raw session or turn identifier
is printed.

To uninstall, remove only the ActiveImpact event entries and copied scripts.
Remove `activeimpact_session_start_v1.rb`, `activeimpact_task_start_v1.rb`,
`activeimpact_permission_request_v1.rb`, `activeimpact_stop_v1.rb`, and
`activeimpact_interrupt_v1.rb`, plus `activeimpact_codex_bundle_setup_v1.rb`;
leave other hook entries and scripts intact.
Expired state is removed when read; no user-global hook or Codex configuration
is changed.
