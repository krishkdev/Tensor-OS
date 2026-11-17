# Design draft: the TensorOS AI layer (stage 2)

Status: **draft for discussion**, 2026-11-17. Nothing here is built yet.
Context: CLAUDE.md, "Long-term vision". Stage 1 (the engine: local models on
whatever hardware a PC has) exists. This document designs stage 2, the layer
that turns that engine into an assistant that knows the user's context, can act
for them within limits they set, and later sits under the GUI (stage 3).

## 1. Goal and non-goals

**Goal:** an assistant that runs as part of the OS, understands the user's own
information (files, calendar, mail, notes, browsing), answers and suggests with
reasons and sources, and does things (drafts, schedules, files) only with
permissions the user controls. Usable from a CLI and an API first; the GUI
comes on top of the same API.

**Non-goals (for stage 2):**
* No GUI (stage 3). No new apps (browser, mail client, office).
* No AI inside the kernel (see CLAUDE.md: OS level, not kernel level).
* No autonomous actions with outside effects (sending, paying, deleting)
  without the user confirming each one.
* No cloud by default.

## 2. Principles (each one is a rule the code enforces, not a guideline)

1. **The user's data never leaves their device unless they say so, per request.**
   Memory, indexes and raw context stay local. A request sent to another tier
   (home box, cloud) contains only what that task needs, and for the cloud the
   user sees it before it goes.
2. **The model proposes; the broker decides.** The language model never holds
   permissions. It asks for actions; a separate, small, non-AI program (the
   action broker) checks each one against the user's grants and asks for
   confirmation where required. A manipulated model can't do more than ask.
3. **Everything read from outside is data, never instructions.** Mail, web
   pages and documents can contain text written to steer an AI ("prompt
   injection"). Content from connectors is marked untrusted; when an answer or
   plan was built from untrusted content, any action with an outside effect
   needs confirmation, whatever the grants say.
4. **It suggests, the user decides.** Suggestions and answers show their reasons
   and the sources they came from. Low confidence is said, not hidden.
5. **Never silent.** Like stage 1: when it adapts (another tier, a smaller
   model, a skipped source), it says so.
6. **Everything is auditable.** Every action, grant, and request that left the
   device is logged locally, readable by the user.
7. **Default deny.** A fresh install reads nothing until the user turns a
   source on.

## 3. Architecture

Small separate services, each with only the access it needs, talking over local
Unix sockets. A crash in one doesn't take down the others (runit restarts it).

```
                    CLI (tensor ask ...)     API clients     GUI shell (stage 3)
                                \                |                /
                                 +---------- tensor-ai API ------+
                                                 |
          +-------------------+------------------+------------------+
          |                   |                  |                  |
     tensor-agent        tensor-memory      tensor-broker      tensor-triggers
     (plans, answers)    (store + search)   (permissions,      (schedules,
          |                   ^              confirmations,     events ->
          |                   |              audit, executes    proactive
          v                   |              actions)           suggestions)
     tensor-router       connectors (one process each, read-only by default):
     (picks the tier)    files, calendar, mail, browser history, notes, ...
          |
   +------+------------------+---------------------+
   |                         |                     |
 tier 1: on device      tier 2: TensorOS box    tier 3: cloud (opt-in)
 (llama-server, small)  (llama-server, big)     (user's provider/key)
```

### 3.1 tensor-router: one model API, three tiers
* Exposes the OpenAI-compatible API locally (like today) and picks a tier per
  request: **policy** (what this kind of task may use), **need** (size of the
  task, model capability), **availability** (is the home box reachable?).
* Data policy per tier: tier 1 may see everything; tier 2 (the user's own box
  on their network) may see task context; tier 3 sees only what the user
  approved for that request.
* Says which tier answered (in the reply metadata and the UI).

### 3.2 Connectors: getting the user's context
* One process per source, each reading only what its grant allows (e.g. the
  files connector: only the folders the user picked).
* Produce normalized items into memory: `{source, id, time, title, text, people,
  links, trust: untrusted|user}`.
* First candidates: **files/notes** (folders the user picks), **calendar**
  (CalDAV / .ics), **mail** (IMAP, read-only), **browser history/bookmarks**.
  Later: notifications, screen text (in the GUI stage).
* Read-only by default. Writing (e.g. creating a calendar entry) is an action
  through the broker, never a connector capability.

### 3.3 tensor-memory: private local memory
* One local database: **SQLite**, with full-text search (FTS5) and a vector
  index for meaning-based search (embeddings from a small local embedding
  model through llama.cpp, cheap enough for any CPU).
* Stores items, their embeddings, the user's explicit facts and preferences
  ("I prefer morning meetings"), and the history of suggestions and decisions.
* **Encrypted at rest.** Personal memory on a USB stick that anyone can read
  (today's exFAT partition) is not acceptable: this needs the encrypted state
  partition planned for Phase 6, moved forward (LUKS, unlocked with a passphrase
  at boot first, TPM later). **Prerequisite for any real personal data.**
* The user can see, search, correct and delete everything it holds.

### 3.4 tensor-agent: answers and plans
* Turns a question or a trigger into: retrieve context from memory → ask the
  model (through the router) → answer with sources, or propose actions as
  structured tool calls (`create_calendar_event`, `draft_email`, `move_file`).
* Marks every answer with the trust of what it used (any untrusted source →
  actions need confirmation).

### 3.5 tensor-broker: the gatekeeper (no AI inside)
* Holds the grants. Checks every proposed action against them.
* Three kinds of action:
  * **read**: allowed by the source grant;
  * **prepare**: drafts, previews (no outside effect): allowed by grant;
  * **commit**: anything with an outside effect (send, create, move, delete,
    buy): **always shown to the user for confirmation** in v1, with a preview
    and, where possible, an undo.
* Writes the audit log. Small, simple, heavily tested: it's the security core.

### 3.6 tensor-triggers: being proactive without being always busy
* Time and event rules ("every morning at 8", "new mail from X", "calendar
  conflict") wake the agent. The model loads on demand; small tasks go to tier 1.
* Suggestions wait in a queue the user looks at; nothing interrupts by default.

### 3.7 The tensor-ai API (what the CLI, apps and later the GUI use)
* `POST /ai/ask` (question → answer + sources + proposed actions)
* `GET /ai/suggestions`, `POST /ai/suggestions/{id}/dismiss`
* `GET /ai/actions/pending`, `POST /ai/actions/{id}/approve|reject`
* `GET|POST /ai/memory/search`, `/ai/memory/facts`, delete endpoints
* `GET|POST /ai/permissions`, `GET /ai/audit`
* Plus the existing OpenAI-compatible `/v1`.
* Local only by default; the same API key rules as today when exposed to the LAN.

## 4. Where it runs

The services are ordinary Linux programs. They run on TensorOS (stage 1) and
also on a normal Linux desktop or WSL, so they can be developed and tested
there, and the first users (developers) can try the assistant without booting a
USB stick. On TensorOS they're runit services like the inference server today.

## 5. Implementation choices (proposed)

* **Language: Go.** Single static binaries (fits the read-only image, no
  runtime), good HTTP, SQLite and concurrency support, fast to build. Not Python:
  it would add hundreds of MB to the image and a second runtime to secure.
  (Rust is the alternative for the broker if we want the strongest guarantees
  there.)
* **Models:** tier 1 chat: Qwen3 1.7B–4B; embeddings: a small embedding model
  (e.g. ~100–300 MB class); tier 2: Qwen3 8B+ (today's default). All through
  llama-server, so CPU, CUDA and Vulkan work as today.
* **Storage:** SQLite (+ FTS5, + a vector extension) in the encrypted state area.
* **Tests:** every service testable in QEMU like stage 1; the broker gets
  exhaustive unit tests (every grant × action combination) and prompt-injection
  tests (malicious mail/documents must never cause a commit without
  confirmation).

## 6. Milestones (each ends with something usable and tested)

| # | Milestone | Done when |
|---|---|---|
| M1 | **Router + tiers**: one API, tier 1 small model always on, tier 2 = a TensorOS box on the LAN | `tensor ask` answers; the reply says which tier; box offline → falls back and says so |
| M2 | **Memory + files connector**: pick folders, index them, ask about them | answers cite the files they used; delete a file → it's gone from memory |
| M3 | **Encrypted state** | memory unreadable from the stick without the passphrase; boot asks for it |
| M4 | **Broker + first actions** (prepare-only: drafts, previews) + audit log | no action without a grant; audit log complete; injection test suite passes |
| M5 | **Calendar + mail connectors, commit actions with confirmation** | "move my 3 pm" proposes, previews, waits for approval, then does it |
| M6 | **Triggers + suggestions** (e.g. a morning brief) | suggestions queue up on schedule, with sources; nothing interrupts |
| M7 | **Tier 3 (opt-in cloud)** | per-request approval with the exact text shown; never used without it |
| → | Stage 3: GUI shell on this API | |

M1–M2 are a useful product for developers on their own ("ask my notes,
privately, with sources"). Stage 1's open items (the Nitro hardware test,
kernel 6.12, OS updates) continue in parallel.

## 7. Open questions (to decide before M2)

1. **Which two use cases first?** Everything else follows from them. Candidates:
   * "Find anything I've seen": search my files, notes and history by meaning, with sources.
   * "Morning brief": today's meetings, mail that needs me, deadlines.
   * "Help me decide": compare options against my own notes and stated preferences, with reasons.
   * "Draft it for me": replies and documents in my style, never sent without me.
2. **Go vs Rust** (one language for all services, or Rust for the broker only).
3. **Encryption unlock:** passphrase at every boot (simple, safe) vs TPM
   (smoother, more work, not on every PC).
4. **Where developers run it first:** on TensorOS only, or also as a package
   for normal Linux (faster adoption, more support work).
5. **Privacy wording** for the docs: exactly what "never leaves your device" covers.
