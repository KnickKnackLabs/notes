# Contributing to notes

`notes` is a mise-backed CLI for encrypted Markdown repositories. Changes often
cross Git, git-crypt, filename obfuscation, and local status-suppression
boundaries, so preserve those contracts while keeping the command surface
simple.

## Structure

```text
notes/
├── .github/workflows/ # Hosted macOS and Linux validation
├── tasks/             # Public CLI commands and task-local orchestration
├── assets/            # Public README artwork
├── hooks/             # Installed Git hook components and templates
├── lib/               # Shared Bash and Python domain logic
├── test/              # BATS behavior and integration tests
├── test/python/       # Focused Python tests
├── mise.toml          # Tools, settings, and convention lint configuration
├── README.tsx         # Programmable README source
└── README.md          # Generated user-facing introduction
```

Task scripts may use `$MISE_CONFIG_ROOT`. Shared libraries must locate their
own files from `BASH_SOURCE`, and tests derive the repository from
`$BATS_TEST_DIRNAME`; an agent shell can inherit an unrelated
`MISE_CONFIG_ROOT` from its launcher.

## Local setup

```bash
mise trust
mise install
mise run dev:doctor
mise run dev:test
```

Edit `README.tsx`, then regenerate and verify the checked-in Markdown with:

```bash
readme build
readme build --check
```

The optional local convention hook is clone-local. Install it when useful:

```bash
codebase pre-commit
```

## Tests

Tests call Notes through `mise run` so they exercise Usage parsing, declared
tools, and the package-scoped `NOTES_CALLER_PWD` contract.

```bash
mise run dev:test                         # BATS and Python suites
mise run dev:test test/changes.bats       # run one BATS test file
mise run dev:test --filter suppression    # filter BATS test names
mise run dev:test test/python/test_audit.py
mise run dev:test --jobs 1                # serial BATS debugging
```

BATS owns option parsing, default-target selection, target expansion, and
parallel-runner validation. The public test task runs both BATS and Python when
called without arguments, routes an explicit Python test path to pytest, and
otherwise forwards every argument unchanged to BATS. `test/setup_suite.bash`
establishes the repo-local tool environment and deterministic fixture Git
identity once per BATS invocation.

Notes uses eight BATS workers across test files. The runner sets BATS's native
per-file guard so mutable paths and repositories remain isolated under each
test's `$BATS_TEST_TMPDIR`, while tests within one file stay serial.
Split large suites along coherent fixture and behavior boundaries when that
exposes useful independent work. Do not introduce shared test repositories,
fixed temporary paths, live services, or ambient signing dependencies.

## Encryption and Git safety

Use throwaway repositories for tests. Never run setup, lock, obfuscation, hook,
or commit tests against a real notes checkout. Keep commits and tags in test
fixtures unsigned so an ambient agent signing policy cannot affect behavior.

Changes to readable/obfuscated reconciliation must cover interrupted or stale
states, custom notes directories, spaces and non-ASCII paths where relevant,
and the Git index flags that hide readable working copies. A faster path is not
correct if one stale entry can prevent valid entries from being reconciled.

## Validation

Before opening or updating a PR, run the checks that prove the touched surface:

```bash
mise run dev:doctor
mise run dev:test
codebase lint "$PWD"
readme build --check
git diff --check
```

Use focused tests during iteration and the complete suite once the change shape
is stable. Pull requests and main run the same suite and configured lints on
macOS and Linux. Notes currently has no release step in ordinary contribution
work; merging and tagging require separate maintainer authority.
