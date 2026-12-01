# Working on Jac

**Make the smallest reasonable change that correctly solves the underlying
problem while preserving existing behavior and architecture.**

Jac is feature-saturated, so most changes should be small, targeted fixes or
improvements to existing functionality. The rules below are strong defaults
for every change you write and every pull request you review. Where a problem
genuinely needs an exception to a default, take it and explain it in the PR
description.

Setup, code rules and release notes are in `CONTRIBUTING.md`. Some subsystems
add their own test rules: `jac/jaclang/scale/tests/TESTING.md` and
`jac/jaclang/byllm/tests/TESTING.md`. Read the one for the area you touch.

## Agent behavior

1. Understand the problem before you edit code.
2. Read the relevant implementation, the tests that cover it, and the
   subsystem documentation.
3. Identify the root cause and the smallest viable solution before you
   implement anything.
4. Do not make speculative fixes or unrelated improvements.
5. Do not add defensive checks, configuration options, dependencies or
   fallback mechanisms that the problem does not require.
6. Never modify a test merely to make an incorrect implementation pass.
7. Do not expand the scope of the task on an assumption.
8. If the requested scope cannot solve the problem, explain the limitation
   before you go beyond it.
9. Review your own diff for unnecessary changes, duplication and unintended
   behavior.
10. Report clearly what you implemented and what your validation showed.

## Kinds of change

Classify every change, and say which it is in the PR description:

- **Fix:** corrects behavior that violates an existing expectation or
  contract. It must address the root cause, not only the reported symptom,
  and cover the other code paths and edge cases that share the cause.
- **Refactor:** changes internal structure without changing observable
  behavior. If a test expectation has to change, behavior changed and it is
  not a pure refactor.
- **Feature:** introduces new behavior or intentionally improves existing
  behavior, so an improvement counts as a feature. The new behavior must be
  necessary, consistent with existing behavior, and backward compatible where
  that applies.

Keep refactors and behavior changes in separate PRs whenever practical: the
refactor first, with no behavior change and existing tests unchanged, then the
fix or feature on top. Smaller PRs get reviewed and merged faster.

A fix may include a refactor when the restructuring is genuinely necessary to
implement the fix safely or correctly. Explain in the PR description why the
two cannot reasonably be separated.

## Scope and size

- **Scope:** every changed line must serve what the PR title says. No
  unrelated refactors, renames or drive-by cleanups, and no behavior change
  that the title or description does not mention.
- **Size:** fit the implementation to the problem. The goal is no unnecessary
  complexity, not the lowest line count. A larger implementation is fine when
  the problem genuinely requires it; give the technical reason in the PR
  description.
- If a change grows well past what the problem seemed to need, check whether
  it patches a symptom or reimplements something the codebase already has.

## Architecture and reuse

Before you introduce a new helper, abstraction, module, cache or dependency:

1. Understand the architecture of the subsystem. `CONTRIBUTING.md` lists each
   package's charter and the layering rules.
2. Identify which component or layer owns the responsibility, and make the
   change there.
3. Search for an existing implementation or utility that already does the
   job, and use it.
4. Follow the established patterns and conventions of the surrounding code.
5. Do not add an abstraction before the code needs it, and do not build a
   parallel implementation of behavior that exists elsewhere.

## Tests

1. Prefer extending an existing test when it covers the same behavior.
2. Add a new test for a genuinely distinct regression scenario or a
   previously uncovered execution path, and justify it in the PR description.
3. Do not add redundant tests. Use one table-driven test for multiple inputs,
   not one test per input.
4. Reuse existing fixtures and helpers, and match the setup of sibling tests.
5. Do not write a subprocess, server or cluster test when an in-process test
   can prove the same thing.
6. Report the test counts before and after in the PR description. The count
   informs the reviewer; it does not measure test quality, so do not optimize
   for it at the expense of test quality.

## Verify the behavior

Passing tests alone do not prove a change is correct. Before you call it done:

1. Reproduce the original issue, where that applies.
2. Confirm the expected behavior after the change.
3. Run the existing tests that cover the area.
4. Check the other execution paths and edge cases the change affects.
5. Confirm that existing functionality still works.
6. Run the format and lint checks from `CONTRIBUTING.md`.

## The PR description

State:

- the classification: fix, refactor or feature;
- what changed and why, and for a fix, the root cause;
- how you verified it: what you reproduced and what you ran;
- the test counts before and after, with the reason for any new test;
- the reason for any exception: a refactor inside a fix, or an implementation
  significantly larger than the problem suggests.

## Reviewing a pull request

Read the existing code and the related tests before you judge the diff, then
review it against the rules above for correctness, scope and unnecessary
complexity.

1. **Classify** the PR as a fix, refactor or feature, and say which in your
   summary. If it mixes a refactor with a behavior change, ask for a split
   unless the PR explains why the two cannot reasonably be separated.
2. **Scope:** flag unrelated refactors, renames, drive-by cleanups, and any
   behavior change the title or description does not mention.
3. **Size:** judge the implementation against the problem it solves, not by
   lines added versus removed. Flag unnecessary abstractions, duplicated
   logic and excessive complexity, and name the hunks that could be dropped.
   Ask for a technical justification when the implementation is significantly
   larger than the problem suggests and the PR gives none. Do not penalize a
   larger implementation that the problem genuinely requires.
4. **Architecture and reuse:** check that new code sits in the component that
   owns the responsibility, and that no existing function or utility already
   does the job. Where one does, point to it.
5. **By type:**
   - Fix: confirm it addresses the root cause and the other code paths and
     edge cases that share it. Flag a change that fixes the symptom while
     leaving the underlying design or problem intact.
   - Refactor: confirm behavior is unchanged. An edited test expectation
     means behavior changed, so flag it.
   - Feature: confirm the new behavior is necessary, consistent with existing
     behavior, and backward compatible.

   For every type, check for regressions and unintended behavior in existing
   paths.
6. **Tests:** flag redundant tests, one test per input where a table would
   do, a subprocess, server or cluster test where an in-process test would
   prove the same thing, and a test changed only to make the implementation
   pass. Do not flag a new test that covers a distinct scenario or an
   uncovered path, or a higher test count on its own.
7. **Report** what changed and why, the classification, and any root-cause or
   regression concerns.

Raise only findings that would change the PR, and tie each one to specific
lines and what should change. Do not comment on style that the formatter and
linter enforce, or on personal preference.

Do not give a high confidence score to a PR that is correct but mixes
unrelated changes, duplicates existing code, or carries unnecessary
complexity. Lower the score and list what to cut or split. Size that the
problem requires is not a reason to lower it.
