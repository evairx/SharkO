# OpenAI Codex (adapted text, no code)

`src/app/codex/prompt.zig` holds SharkO's system prompt for Codex. It is adapted from the Codex
CLI's base instructions, `codex-rs/models-manager/prompt.md` in https://github.com/openai/codex
(Copyright 2025 OpenAI), licensed under the Apache License 2.0 (`LICENSE` here; `NOTICE` is the
project's notice file, kept as the license asks).

Changes: the assistant is SharkO's instead of Codex; the coding agent's files, shell, patches,
tests and AGENTS.md became the presentation editor's slides, elements, deck tools and selected
elements; the final message is plain text because SharkO's chat does not render Markdown. The
sections (personality, preambles, planning with `update_plan`, task execution, validating, ambition
vs. precision, progress updates, final message) keep the Codex CLI's structure and much of its
wording. The `update_plan` tool in `src/app/codex/tools.zig` keeps the Codex CLI's name,
description and schema.

Since 0.1.0-canary.22 the question tool follows the Codex CLI's `request_user_input`: the tool
schema in `src/app/codex/tools.zig` keeps its name and most of its schema wording
(`codex-rs/core/src/tools/handlers/request_user_input_spec.rs`), allowing up to five options and
saying the user can type their own answer; `src/app/ask.zig` keeps its request and answer shapes
(`codex-rs/protocol/src/request_user_input.rs`, answers as `{"answers":{"<id>":{"answers":[...]}}}`
with "user_note: " before a typed answer); the guidance on when to ask in `src/app/codex/prompt.zig`
is adapted from `codex-rs/collaboration-mode-templates/templates/default.md` and `plan.md`. The
code that shows and answers the questions is SharkO's own Zig.

No Codex source code is compiled into SharkO.
