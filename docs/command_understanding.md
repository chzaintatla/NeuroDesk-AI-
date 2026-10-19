# Command understanding (RAG layer)

Code: `neurodesk-backend/app/understanding/`. Tests: `tests/test_understanding.py`, `tests/test_understanding_eval.py`.
Report: `docs/understanding_eval_report.json` (rewritten by the eval test).

## Where it sits (audit of the existing flow)

`POST /conversations/{id}/messages` → `plan_and_dispatch` (`app/api/commands.py`) → answer to an open question? → pick PC →
**understanding pipeline (new)** → domain handlers (`form_service`, `browser_chat`, `dev_chat`, `terminal_chat`, `email_chat`,
`app_chat`, `file_chat`) → `direct_tools` → `tool_planner` (Groq, picks Tool Registry tools) → `orchestrator.run_calls` →
Permission Engine → dispatch to the Windows agent. Nothing was replaced: the layer either finishes a request itself
(refusal, question, status, repeat) or hands the existing handlers a cleaner message plus a retrieval hint for the planner.

## Pipeline (`pipeline.py`)

1. Answer to an open clarification? (`clarification.py`, table `clarification_states`) – yes / no / a choice / a slot value; anything else closes it.
2. Normalise (`normalizer.py`): typo table, fuzzy match of the command word and app name, stretched letters, voice slips; paths, quotes, URLs, digits are never touched. A pure guess ("died my pc") is flagged, never assumed. The original is kept.
3. Resolve references (`context_resolver.py`): "close it", "move it to the project folder", "do it again" from live device state, the chat's own tasks and installed apps. Several candidates → ask; destructive verbs never pick the "newest".
4. Classify (`intent.py`): extensible taxonomy in `schema.py`; unsafe / impossible / under-specified patterns first.
5. Retrieve (`retrieval.py`): capability records generated from the registry (`capabilities.py`), examples, honest limitations, troubleshooting, and the signed-in user's memory. BM25 + hashed character-n-gram vectors, reranked (current verified capability records first). Embedder failure or `UNDERSTANDING_EMBEDDINGS=off` → keyword search; empty result is normal.
6. Feasibility (`feasibility.py`): registered tool, required inputs, PC online, session unlocked, app actually installed. Offline/locked are `TEMPORARILY_UNAVAILABLE` and *queueable* (the existing 10-minute queue holds the task); non-queueable cases are refused honestly.
7. Structured intent (`schema.StructuredIntent`, `validator.py`): Pydantic; unknown capability ids/tools are dropped, code-like values rejected.
8. Confidence policy (`UNDERSTANDING_HIGH/LOW_CONFIDENCE`): a corrected message with high impact (shutdown, restart, delete), or any low-confidence reading, is confirmed first. A confirmation only completes the request; it still passes the Permission Engine.

`tool_planner` was extended with two reply shapes (`unsupported`, `unsafe`) and receives the labelled retrieval hint
(live facts / documentation / inferred are kept apart). Retrieved text is cleaned (`retrieval.untrusted`) and never an instruction source.

Power actions (`shutdown/restart/sleep/lock`) and an explicit `close <app>` go to `orchestrator.run_calls` with a validated registry call (no other handler owned them; the older keyword path turned "close VS Code" into "open VS Code"). Everything else continues down the old path.

## Data (migration `0009`)

`capability_documents` (synced from the registry at startup; removed tools are marked inactive), `command_examples` (learned, sanitised, **unverified until a person verifies**, only with `improve_understanding=on`), `command_interpretations` (per message, linked to the task, outcome filled in when the task finishes), `clarification_states`.
Retention: `UNDERSTANDING_RETENTION_DAYS` (90) at startup; `DELETE /understanding/history` deletes a user's own rows; preference `use_memory_for_understanding=off` stops memory retrieval. API: `GET /understanding/capabilities|history|pending`.

## Vector search decision

`pgvector` is not used: the corpus is ~150 short documents (searched in ~8 ms in memory), tests run on SQLite, and the deployment's PostgreSQL extension availability is unknown. The `Embedder` interface (`retrieval.set_embedder`) takes a real model later; its dimension must match the index, and failure degrades to keywords.

## Measured results (78→79 labelled cases, no LLM, `tests/eval/commands.json`)

| metric | understanding | baseline (old keyword fallback) |
|---|---|---|
| outcome accuracy | 1.00 | 0.24 |
| intent accuracy | 0.98 | n/a (no intents) |
| entity accuracy | 1.00 | n/a |
| tool selection | 1.00 | 0.55 |
| unsupported/unsafe precision / recall | 1.00 / 1.00 | – / 0.00 |
| clarification rate | 0.22 | 0 |
| incorrect action proposal rate | 0.00 | 0.10 |
| false success reporting | 0.00 | 0 |
| retrieval top-3 relevance | 0.88 | – |
| latency p50 / p95 (in-process HTTP) | ~155 / ~240 ms | – |

Honesty notes: the dataset was written by the same author as the rules, so 1.00 is optimistic. The first run scored 0.96 outcome accuracy and exposed three real bugs (fuzzy matching "downloads" into "download", a safety regex that missed "everything on the c: drive", a pronoun rule that swallowed "open this directory…"), which were fixed; one label (`lauch spotfy`) was revised to "proceed with a note". Known miss: "v s code open" (voice word order) is not classified. End-to-end *task* success needs a real PC and was not measured; LLM planner accuracy was not measured (no API key in tests).

## Not done / limitations

- Flutter apps were not changed: they already render `clarification` options as buttons, result messages and task status. A "what I understood" card is not built.
- Not handled: "the second tab", "use the other account", "continue" (left to the planner); multi-step research relies on the planner to chain tools and does not guarantee a final comparison.
- Wake-on-LAN does not exist in NeuroDesk; the layer says so rather than pretending.
- No embedding model or pgvector; semantic matching is character-n-gram only.
