# VibesDeGoGo Development Rules

Rules for AI agents working on the VibesDeGoGo repository itself.

## 1. Do not run VDGG on VDGG itself
- When modifying this repository (`VibesDeGoGo`), **do not** start a VDGG session (`vdgg_state_init`, `/vdgg`, `/vibesdegogo`).

## 2. Always write and run tests for every change
- Whenever you add a feature, fix a bug, or change behavior, **always add or update tests** covering the change (including regression tests for fixed bugs).
- Before committing, opening a PR, or cutting a release, **always run the full test suite** and confirm it passes under both `bash` and `zsh` (do not rely on running only a subset of tests):
  ```bash
  bash tests/run-all.sh
  ```
- Also run syntax checks (`bash -n`) on any modified shell scripts.
- Keep shared files in sync between `skills/vibesdegogo/` and `.agents/skills/vibesdegogo/` (verified by `tests/test-edition-sync.sh`).
