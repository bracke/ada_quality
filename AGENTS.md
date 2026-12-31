# Agent instructions

Use Ada 2022 for automation, including builds, tests, fixture generators,
benchmarks, release checks and CI helpers. Do not create, generate, restore
or run scripts. This includes temporary wrappers and inline interpreter
commands. Use the existing compiled tools and pass arguments directly.
If a tool is missing, implement it in Ada and document how to build and
test it. Keep test inputs as data and use compiled helpers for executable
fixtures. Keep script syntax samples confined to parser input.

Run `alr test` from the repository root. Keep the build and test commands
as separate Alire actions in `alire.toml`.

## Test fixtures

Build the full test project so `execution_fixture` sits beside
`ada_quality_tests`. The execution test copies it to paths with spaces to
exercise stderr capture, signals, exit status 124 and descendant cleanup.
