# Codex session context adapter

Version 1 targets [local Codex command hooks](https://developers.openai.com/codex/hooks/)
on macOS and Linux, including CLI and desktop clients that support project
hooks. Codex loads project hooks only from trusted project layers. Review and
trust this command in Codex before using it. Windows command configuration and
cloud orchestration are not covered by this example.

## Install

1. Install ActiveImpact in the Ruby environment used by the project.
2. Copy `v1/session_start.rb` to `.codex/hooks/activeimpact_session_start_v1.rb`
   in the Git worktree. Keep the script inside the trusted project.
3. If `.codex/hooks.json` already exists, merge only the `SessionStart` entry
   from `v1/hooks.json` into it. Preserve all existing events and handlers. If
   the file does not exist, create it from the example.
4. Open `/hooks` in the Codex CLI, or Review hooks in the desktop app, and
   review the exact project command.

The configured project hook sets `ACTIVEIMPACT_CODEX_SESSION_HOOKS=1`. Without
that explicit opt-in, the adapter exits quietly. Codex loads project hooks only
from trusted project layers. The adapter also stays quiet in plan permission
mode and for unsupported event payloads.

## Behavior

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

## Validation scope

Offline RSpec covers event input/output, real temporary Git projects, missing
Git simulated as `ENOENT`, missing ActiveImpact through a Ruby subprocess,
concurrent sessions, and the files inside the built gem. On the ActiveImpact
checkout, one warmup plus five local startup runs measured a 0.2468-second
median and 0.3688-second maximum. This measures the adapter in-process, not the
Codex client or UI. Hook trust, live CLI/desktop behavior, Windows commands,
and cloud orchestration were not tested live.

## Verify and uninstall

Start a new Codex session in the trusted project, then resume or compact it.
The first event should create one private state file; later events preserve its
base and identity. Pending actions appear only when present. No repository path
or raw session identifier is printed.

To uninstall, remove only this `SessionStart` matcher and the copied adapter
script. Leave other hook entries intact. Expired state is removed when read;
no user-global hook or Codex configuration is changed.
