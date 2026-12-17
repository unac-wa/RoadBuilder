# Issue tracker: GitHub

Issues and specs for this repository live in GitHub Issues. Use the `gh` CLI for all operations.

## Conventions

- Create issues with `gh issue create --title "..." --body "..."`.
- Read issues with `gh issue view <number> --json number,title,body,labels,comments`.
- List issues with `gh issue list` and the appropriate state or label filters.
- Link parent and child work with GitHub sub-issues when available. Otherwise, include `Part of #<parent>` in the child issue.
- Represent ticket dependencies with GitHub's native issue dependencies when available. Otherwise, list blockers in the issue body.
- Apply `ready-for-agent` to approved implementation tickets when that label exists in the repository.
- Infer the repository from the local Git remote and verify the target repository before the first issue creation.

## Pull requests as a triage surface

No. Pull requests are not used as a feature request surface.

## When a skill says to publish to the issue tracker

Create a GitHub issue in this repository.
