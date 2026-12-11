---
title: Domain contracts and events
applies_to:
  - "lib/athena/**"
read_when: "changing domain behavior or cross-context events"
---

# Domain contracts

Read the relevant context facade and module documentation before changing behavior.

- Content owns authoring and search. Keep derived search data consistent through indexing workers and the backfill task, including deletions and changes to block text.
- Library question exports belong to Content. Reuse library read scopes and filters, validate course access before allowing its pinned bank to grant access, and recheck selected IDs at download time. Export only individual `quiz_question` blocks; report other selected types instead of silently ignoring them or expanding exams. Keep format limitations visible in the export UI and reject unsupported question content rather than losing it silently.
- Library question imports require `library.create` and create new private templates owned by the importing user; never trust file IDs, ownership or visibility. Skip unsupported or invalid individual questions and report their titles and reasons. Reject malformed files before creating records. Bound uploads and parser depth, disable XML DTDs/entities, do not intern uploaded names as atoms or fetch referenced resources, and convert rich text into supported TipTap nodes rather than storing raw HTML.
- Learning owns submissions, grading and progress. Gamification reacts to learning facts through `ActivityListener`; do not couple Learning mutations directly to XP writes. Preserve deduplication and idempotency when replaying jobs or events.
- Surveys are standalone questionnaires delivered through course survey blocks. They are not graded, award no XP and collect no engagement telemetry. Preserve branching, resume behavior and cohort privacy in results and exports.
- Survey question codes are unique within a survey and remain stable on reorder. Answer/item codes are author-entered strings unique within their option, row or pair list. Never generate numeric or reserved Other codes automatically. Uncoded drafts are allowed; publication requires a complete codebook. Preserve existing stored codes. They are analysis metadata: internal answer keys and branching continue to use stable UUIDs. Copies of questions receive fresh question codes; new survey versions retain their codebook. Do not treat nominal answer codes as quantitative measurements.
- Other is one selected answer in choice limits. Nonblank write-in text selects Other; selected Other requires nonblank text. Validate configured selection counts and allowed choices on the server in both preview and player, reject invalid saves, and block navigation and completion until errors on the active path are corrected.
- Survey pages are ordered, contiguous question blocks. Cross-page moves must atomically save the destination page and local index, then renumber global positions; page dividers must stay outside draggable question cards. Inserting a page shifts subsequent page keys and `goto_page` targets together. Do not remove the last question from a page targeted by a branching rule. Layout mutations must enforce survey editability in the context.
- Survey previews and respondent screens share Flow screen navigation and honor the persisted pagination mode. In by-page mode, render the whole current page, evaluate rules on all its questions, and keep history of the actual screens visited.
- Survey welcome and thank-you documents are TipTap metadata. Merely opening a survey creates no response; explicit Start creates an in-progress response, a returning respondent is offered Continue, and a completed response shows the thank-you document.
- Execution runs untrusted code and SQL. Preserve isolate restrictions, time/memory/output limits, SQL restrictions, cleanup, family dispatch and verifier semantics. Do not relax controls to make a failing example pass.
- PubSub listeners, caches and Oban workers affect observable behavior. Trace producers and consumers before changing event shapes or topics. Keep workers safe to retry; do not broadcast success for failed writes.

Use [architecture.md](architecture.md) for ownership and [security.md](security.md) for visibility and privacy.

## Media upload settings

Keep general file extensions and per-file limits centralized in `Athena.Media.Config`: attachments, assignments and personal files share formats and a 2 GiB limit; videos use the same size limit with video extensions. Keep image/avatar and parser-based import limits specific to their purpose. Normalize missing browser MIME types in Media metadata validation before requiring the field.


## Multicode blocks

Content owns the shared prompt and test cases, and a language-keyed map of code
variants with their own starter code, reference solution, time limit and memory
limit. SQL is excluded. A student language requires a nonblank reference solution
and a nonempty shared suite that passes CodeChallenge validation. Authoring can
retain unfinished variants and test rows.

For older blocks with per-language tests, use the active author's suite if valid,
then the first valid suite in language order. Save the chosen suite at block level
on the next write, including when the author changes tabs.

Keep the submitted language explicit and validate it against persisted content or
the exam question snapshot before execution. Reuse CodeChallenge, the existing
execution workers and Verifier; do not add a separate grading engine. Student
drafts preserve each language independently, and a delayed autosave must not
change the selected language. Never backfill or rewrite existing code blocks.
