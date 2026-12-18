# 2026-12-18: an `omp` model label, Claude on an Anthropic API key through OMP

Owner's ask: add an Anthropic API key to Orca, or to OMP in Orca.

When the Claude account hits its 5-hour or weekly limit, every Claude label (opus, sonnet, haiku, fable) stops and the
station skips its slot. The new `omp` label sends the run to OMP (`--agent omp`, which Orca ships) with a model such as
`anthropic/claude-opus-5-5`. OMP reads `ANTHROPIC_API_KEY` (from `~/.omp/.env` or OMP's environment in Orca), so it is
billed per token and the tick never counts it as limited. The key goes to OMP only: exported for Claude Code it would
move every Claude bot off the subscription. No default chain uses it; add it last in a chain (docs/INSTALL.md, step 5).
