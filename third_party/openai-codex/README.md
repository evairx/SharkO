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

No Codex source code is compiled into SharkO.
