# Working on Jac

**Make the smallest reasonable change that correctly solves the underlying problem while preserving existing behavior and architecture.**

Jac is feature-saturated, so most changes should be small, targeted fixes or improvements to existing functionality. These guidelines apply to every change you implement and every pull request you review. They are strong defaults; when a problem genuinely requires an exception, explain why in the PR description.

Setup, code rules and release notes are in `CONTRIBUTING.md`. Some subsystems add their own test rules: `jac/jaclang/scale/tests/TESTING.md` and `jac/jaclang/byllm/tests/TESTING.md`. Read the relevant documentation before working in those areas.

## Agent behavior

1. Understand the problem before editing code.
2. Read the relevant implementation, existing tests and subsystem documentation.
3. Identify the root cause and the smallest viable solution before implementing anything.
4. Do not make speculative fixes, unrelated improvements or assumptions about requirements.
5. Do not introduce defensive checks, configuration options, dependencies or fallback mechanisms without a genuine need.
6. Never modify tests merely to make an incorrect implementation pass.
7. If the requested scope cannot solve the problem, explain the limitation before expanding it.
8. Review your own diff for unnecessary changes, duplication and unintended behavior.
9. Clearly report what you implemented and what validation you performed, including anything you could not verify.

## Kinds of change

Classify every change in the PR description:

- **Fix:** Corrects behavior that violates an existing expectation or contract. It must address the root cause and cover other affected execution paths and edge cases.
- **Refactor:** Changes internal structure without changing observable behavior. If a test expectation must change, the behavior has changed and it is not a pure refactor.
- **Feature:** Introduces new behavior or intentionally improves existing behavior. Improvements to existing behavior count as features. New behavior must be necessary, consistent with existing behavior and backward compatible where applicable.

Keep refactors and behavioral changes in separate PRs whenever practical. A refactor should preserve behavior and leave existing test expectations unchanged.

A fix may include a refactor when restructuring is genuinely necessary to implement it safely or correctly. Explain why the changes cannot reasonably be separated.

## Implementation rules

### Scope and complexity

- Every changed line must serve the stated task. Avoid unrelated refactors, renames, drive-by cleanups and undocumented behavior changes.
- Fit implementation size to the problem. Optimize for minimal unnecessary complexity, not the lowest line count.
- Prefer small, focused, independently reviewable PRs.
- If a task requires substantial changes, split it into smaller, logically separated PRs whenever practical. Each PR should have a clear purpose and an independently verifiable outcome.
- Organize dependent PRs in a logical sequence and document their dependencies.
- Do not split changes artificially into tiny PRs that create unnecessary review overhead or leave intermediate changes incomplete or broken.
- A technically justified large implementation does not automatically justify a large PR. Consider whether it can be delivered through smaller, coherent changes.
- If a large PR is unavoidable, explain why decomposition is impractical and provide reviewers with a clear overview.

### Architecture and reuse

Before introducing a new helper, abstraction, module, cache or dependency:

1. Understand the subsystem architecture. `CONTRIBUTING.md` describes package responsibilities and layering rules.
2. Identify which component or layer owns the responsibility, and implement the change there.
3. Search for existing functions, utilities or implementations that already solve the problem.
4. Follow established patterns and conventions in the surrounding code.
5. Avoid premature abstractions and parallel implementations of existing behavior.
6. Do not introduce or modify public APIs, interfaces, defaults or configuration contracts unless required. Consider backward compatibility and downstream consumers.

## Testing and verification

Passing tests alone does not prove a change is correct.

1. Read existing tests covering the affected code before writing new tests.
2. Prefer extending an existing test when it covers the same behavior.
3. Add a new test for a genuinely distinct regression scenario or previously uncovered execution path. Justify it in the PR description.
4. Avoid redundant tests. Use table-driven tests for multiple inputs instead of writing one test per input.
5. Reuse existing fixtures and helpers, following the setup of sibling tests.
6. Prefer in-process tests when they can prove the same behavior as subprocess, server or cluster tests.
7. Reproduce the original issue where applicable and confirm the expected behavior after the change.
8. Check affected execution paths, edge cases and existing functionality for regressions.
9. Run relevant tests and the format and lint checks specified in `CONTRIBUTING.md`.
10. If reproducing the issue requires unavailable infrastructure or external dependencies, explain the limitation and use the strongest available alternative validation.

Report relevant test counts before and after the change. The count informs reviewers but does not measure test quality. Do not optimize for test counts at the expense of meaningful coverage.

## The PR description

Every PR description must state:

- **Classification:** Fix, refactor or feature.
- **Changes:** What changed and why.
- **Root cause:** For fixes, explain the underlying cause.
- **Verification:** What was reproduced, which tests and checks were run, and their results.
- **Test counts:** Relevant counts before and after, with justification for new tests.
- **Exceptions:** Explain any refactor included in a fix or implementation significantly larger than expected.
- **Dependencies:** Identify dependent PRs where applicable.

## Reviewing a pull request

Read the existing implementation and related tests before judging the diff. Review every PR for correctness, scope, architecture, complexity and reviewability.

1. **Classification:** Identify the PR as a fix, refactor or feature. If it mixes refactoring with behavioral changes, request a split unless the author explains why separation is impractical.

2. **Correctness and regressions:**
   - Fix: Verify that the root cause is addressed and other affected paths and edge cases are covered. Flag symptom-level workarounds.
   - Refactor: Verify that observable behavior remains unchanged. Flag changed test expectations.
   - Feature: Verify that the new behavior is necessary, consistent with existing behavior and backward compatible where applicable.
   - For every type, check for regressions and unintended behavior in existing paths.

3. **Scope and architecture:** Flag unrelated changes, incorrect component ownership, duplicated implementations and unnecessary public API or configuration changes. Point to existing functionality when it can be reused.

4. **Size and decomposition:** Evaluate implementation size relative to the problem, not by lines added versus removed. Flag unnecessary abstractions, duplicated logic and excessive complexity, identifying the specific changes that could be dropped.

   Prefer small, focused, independently reviewable PRs. If a PR combines multiple independently reviewable changes or has unnecessarily broad scope, ask the author to split it into smaller PRs. Consider dependencies and whether each part can be safely merged independently.

   Ask for technical justification when a large PR cannot reasonably be decomposed. Do not penalize technically necessary complexity or a larger PR when splitting it would make changes incomplete, unsafe or harder to review.

5. **Tests and validation:** Check that tests cover the relevant behavior and follow the testing rules above. Flag redundant tests, unnecessary subprocess/server/cluster tests, and tests modified only to accommodate an incorrect implementation. Do not flag justified new regression tests or a higher test count on its own. Check whether the reported validation supports the PR's claims.

6. **Review findings:** Raise only findings that would change the PR. Tie every finding to specific lines, explain the problem and state what should change. Do not comment on style enforced by formatters and linters or on personal preference.

Do not give a high confidence score to a PR that is correct but mixes unrelated changes, duplicates existing code or carries unnecessary complexity. Lower the score and identify what should be cut or split. Technically necessary implementation size alone is not a reason to lower the score.
