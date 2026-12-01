# Working on Jac

Jac is feature-saturated, so most changes should be small fixes. A fix that
needs many new lines usually means it patches a symptom or reimplements
something the codebase already has. The rules below apply to every change you
write and every pull request you review in this repository.

Setup, code rules and release notes are in `CONTRIBUTING.md`. Some subsystems
add their own test rules: `jac/jaclang/scale/tests/TESTING.md` and
`jac/jaclang/byllm/tests/TESTING.md`. Read the one for the area you touch.

## Writing a change

1. **Read first.** Read the code you are changing and the tests that cover it
   before you edit anything.
2. **Classify the change** as a fix, a refactor, or a feature (an improvement
   to existing behavior counts as a feature), and say which in the PR
   description.
3. **One kind of change per PR.** Do not mix a refactor with a fix or a
   feature. Split it:
   - PR 1: the refactor only, with zero behavior change and existing tests
     unchanged.
   - PR 2: the fix or feature on top.

   Smaller PRs get reviewed and merged faster.
4. **Stay in scope.** Every changed line must serve what the PR title says.
   No unrelated refactors, renames or drive-by cleanups, and no behavior
   change that the title or description does not mention.
5. **Keep it small.** Add only the lines the stated change needs. If a change
   adds much more than it removes, look for what can be dropped before you
   open the PR.
6. **Reuse before you add.** Before you write a new helper, abstraction, cache
   or module, search for an existing function or utility that already does
   the job. Do not duplicate logic or build a parallel implementation of
   behavior that exists elsewhere.
7. **Follow what is there.** Match the patterns, conventions and architecture
   of the surrounding code.
8. **Do not break existing paths.** Check the edge cases and the other code
   paths your change affects, not only the reported scenario.

What each kind of change must show:

- **Fix:** it addresses the root cause, not only the reported symptom, and it
  covers the other code paths and edge cases that share the cause.
- **Refactor:** behavior is unchanged. If you have to edit a test expectation,
  behavior changed and it is not a refactor.
- **Feature:** the new behavior is necessary, consistent with existing
  behavior, and backward compatible where that applies.

## Tests

1. Read the existing tests that cover the changed code before you write any.
2. For a fix, extend the existing test that covers the changed code instead of
   adding a new one.
3. Add a new test only for a genuinely new, uncovered code path, and justify
   it in the PR description.
4. Use one table-driven test for multiple inputs, not one test per input.
5. Reuse existing fixtures and helpers, and match the setup of sibling tests.
6. Do not write a subprocess, server or cluster test when an in-process test
   can prove the same thing.
7. Report the test counts before and after in the PR description. A fix
   normally keeps the count the same; justify any increase.

## The PR description

State:

- the classification: fix, refactor or feature;
- what changed and why, and for a fix, the root cause;
- the test counts before and after, with the reason for any new test.

## Reviewing a pull request

Review for scope and size as well as correctness. Read the existing code and
the related tests before you judge the diff, then check the PR against every
rule above. In your review:

1. **Classify** the PR as a fix, refactor or feature, and say which in your
   summary. If it mixes them, ask for a split: the refactor first with zero
   behavior change and existing tests unchanged, then the fix or feature on
   top.
2. **Scope:** flag unrelated refactors, renames, drive-by cleanups, and any
   behavior change the title or description does not mention.
3. **Size:** compare the lines added to what the stated change needs. Flag a
   PR that adds much more than it removes without a clear reason, and name
   the hunks that could be dropped.
4. **Reuse:** before you accept a new helper, abstraction, cache or module,
   check whether an existing function or utility already does the job. Flag
   duplication and unnecessary complexity, and point to the existing code.
5. **By type:**
   - Fix: confirm it addresses the root cause, and check the other code paths
     and edge cases that share the cause. Flag a change that fixes the
     symptom while leaving the underlying design or problem intact.
   - Refactor: confirm behavior is unchanged. An edited test expectation
     means behavior changed, so flag it.
   - Feature: confirm the new behavior is necessary, consistent with existing
     behavior, and backward compatible.

   For every type, check for regressions and unintended behavior in existing
   paths.
6. **Tests:** check the PR against the test rules above. Flag a new test
   where an existing one could have been extended, one test per input where a
   table would do, a subprocess, server or cluster test where an in-process
   test would prove the same thing, and an unexplained increase in the test
   count.
7. **Report** what changed and why, the classification, and any root-cause or
   regression concerns.

Do not give a high confidence score to a PR that is correct but oversized,
mixed in scope, or duplicating existing code. Lower the score and list what to
cut or split.
