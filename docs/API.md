# Material Editing API v2

TypeSpec in `service/*.tsp` is the source of truth for routes and schemas. This document explains cross-endpoint behavior, compatibility and integration boundaries. API contracts do not establish backend implementation completion.

The contract extends current `origin/main` (`7563d6d`) and retains its student progress, student grade and agentic Chat contracts. API navigation uses `/api/...` resource paths, matching the existing reference. Operation purposes and detailed rules remain in English descriptions rather than overriding navigation labels with summaries. Educational content in examples may be localized.

Sources: [SciEdu material editing requirements](https://app.notion.com/p/4137dadd804080b68ca1cd463a95513a) and the [existing frontend presentation registry](https://github.com/NYCU-SDC/sciedu-frontend/blob/3fbd5a0cdf047111a33c1b4efff311daa4bc28a6/src/features/courses/player/presentation.ts). The stage and simulation whitelists come from that registry.

## New operations

All paths below have the `/api` prefix and use the `access_token` session cookie.

| Method and path | Permissions | Success |
| --- | --- | --- |
| GET `/courses/{id}/editor` | ADMIN / EXPERIMENTER | 200 EditorDocument, consistent read-only snapshot |
| PUT `/courses/{id}/editor` | ADMIN / EXPERIMENTER | 200 EditorDocument, atomic save and revision+1 |
| POST `/courses/{id}/copies` | ADMIN / EXPERIMENTER | 201 EditorDocument, new DRAFT at revision=1 |
| GET `/chat/presets` | ADMIN / EXPERIMENTER | 200 PresetCatalog, all built-in and custom presets |
| PUT `/experiments/{experimentId}/courses/{courseId}/replacement` | ADMIN / EXPERIMENTER | 200 ManagementExperimentCourseAssignment |
| GET `/chat/course?experimentId=…&courseId=…&pageId=…` | STUDENT and owned scope | 200 `{chatId: UUID \| null}`, lookup only |

Editor preview uses a local frontend controller without real Chat, submission or page-visit side effects. No page-scoped editor, preview API or upstream preset-management write API is added.

## Documents and references

`Materials.DocumentInput` is the writable document. `EditorDocument` adds hydrated resources and server-computed fields; it cannot be sent back unchanged as a write request. Writes reject Course id, revision, status, resources, editable, warnings, displayOrder and timestamps. Put the expected revision in the outer expectedRevision field. Omitting a persisted Page or Block removes its reference, not its Content or Question.

- Course schemaVersion and Course/Page presentation.version are 2. Existing legacy version=1 configuration remains supported by the legacy adapter.
- PageBlock still contains only TEXT, MEDIA or QUESTION references. Simulation, reading-group and answer-reference are presentation nodes, not artificial resources.
- Clients generate Page/Block/node UUIDs and the server preserves them. Reject duplicates across the document, IDs taken from another course/page and reuse after persisted deletion. Cross-page copies and restoration after persisted deletion need new IDs.
- Each resource Block has exactly one same-page node of the matching resource type. TEXT/MEDIA required is false; question input matches Question.type. Question Block order matches depth-first question-node order.
- Answer references target a preceding page in the same course using pageId plus questionBlockId, not a display number or questionId. Reordering/deletion must repair references in the same snapshot or return 422.
- Each page sets `layout.reading` to `split` or `stacked` and `layout.questions` to `row` or `column`. These two choices are independent of each other and of the chat profile.
- A nonempty page starts with exactly one `reading-group`, followed by at most one `answer-reference` and then zero or more `question` nodes. A reading group requires at least one text child and can include images and simulations. Text-only cards are valid. Groups cannot nest and nodes do not carry layout dimensions. Only an empty DRAFT page may temporarily have no nodes.
- The server validates node order, reading-group contents and the maximum of three questions in `row` layout. Template violations return HTTP 422 with type `urn:sciedu:problem:INVALID_TEMPLATE`. The frontend switches the page to `column` when adding a fourth question to a row.
- contextTextIds contains authorized, FK-protected context-only TEXT resources, without a visible body node or a special order=200 convention.
- Preserve preview/previewLabel for static teaching pages. preview=true pages cannot contain simulations. This is distinct from local editor preview.
- Lengths count Unicode code points. Limits: 500 pages; 1,000 Blocks, 1,000 total nodes including children and 100 contextTextIds per page; 5 MiB request JSON and 20 MiB hydrated resource text. Return 413 without truncation.

Runnable examples: [empty/general/SciArg/CCM requests](examples/material-editor.json) and [a complete response](examples/material-editor-response.json). These are contract examples, not the complete production-course migration fixtures.

## Changes to existing operations

| Operation | Change |
| --- | --- |
| GET `/courses` | Each management list item includes required `editable` and `editBlockedReason` using the same usage evidence as editor GET. Compute these for the current results page without hydrating editor resources |
| POST `/courses`, `/content/text`, `/content/media`, `/questions` | Require Idempotency-Key and replay the original resource. Course creation returns revision=1. Coordinate the new header requirement with existing clients |
| GET `/courses/{id}`, `/courses/{courseId}/pages`, `/pages/{id}` | Add optional revision/presentation. Only persisted v2 returns presentation; editor GET never switches the student format. Page.revision is the containing Course revision |
| PUT `/courses/{id}/status` | v2 requires expectedRevision and Idempotency-Key. Legacy bodies and absent headers remain accepted. Backend enforces conditional requirements |
| Legacy Course metadata, Page/Block CRUD and ordering | Valid legacy mutations advance Course revision. V2 returns 409 EDITOR_DOCUMENT_REQUIRED and uses the complete editor document. All writes enforce permanent usage protection |
| Content/Question reads and mutations | Enforce student resource reachability and shared-resource protection. Use copy-on-write for v2/protected references. Formal answer/grading contracts are unchanged |
| GET `/experiments/{id}/courses` | Management may read the original course.preset after completion/archival; unreliable history is LEGACY_UNCONFIRMED. Preserve existing student access and omit management-only preset data |
| Experiment status and course assignment mutations | First ACTIVE permanently freezes course content/preset and associations, including later status rollback/completion/archival |
| POST `/chat` | Empty body or `{}` creates a general chat. General and new course chats return 201 `{chatId}`; existing course bindings return 200 `{chatId}` |
| POST `/chat/{chatId}` | Retain general-chat client preset behavior. Bound course chats resolve their course preset, ignore client overrides and enforce the acceptance-time read-only boundary |
| Chat history/SSE | Add optional Message.errorCode. Preserve origin/main Message.parts/characters/agentRuns, typed StreamEvent, required delta.index and part_end.part. The existing eight event types and unnamed frames are unchanged |

Course reads do not gain an experimentId query. Students still require a PUBLISHED course assigned to their current valid experiment. Owned course-chat history uses the original binding after completion; that does not grant broader historical teaching-material access.

## Transactions, revisions and retries

Use experiment locks when involved, followed by Course locks in UUID order and then Page/Block locks. Document writes, legacy mutations, publication, experiment associations and first ACTIVE must coordinate a consistent protocol, preventing activation between eligibility checks and writes.

Authorize first, then look up successful actor+method+resource-path+Idempotency-Key results, then validate state, revision and references. Hash the complete semantic request, including multipart file digest. Commit successful results and the operation together and retain them for at least 24 hours. Successful replay survives later revision/state changes. Different payloads under the same key and in-flight requests return 409. After retention expires, reconcile unknown outcomes before retrying; do not blindly recreate resources.

A course used by any formally started experiment permanently retains its content and preset. Published courses can be edited in place only if every referencing experiment has never started; enforce publication completeness and retain PUBLISHED. Unconfirmed legacy usage is protected and can be copied instead. Do not expose internal activation/usage timestamps, fabricate historical times or treat NULL as proof of no prior use.

Both management list items and editor documents return `editable: true` with a null reason for confirmed never-used courses, or `editable: false` with `FORMALLY_USED` or `LEGACY_USAGE_UNCONFIRMED`. Batch-compute list editability for the paginated IDs. Re-evaluate editability under the Course lock before writes.

Copies may use protected sources. Remap Page/Block/node/Question/option IDs and internal references, preserve profile/appearance/preset, and share immutable TEXT/MEDIA where appropriate. Do not copy student data, experiment associations or chats. Return a warning when correct answers are not copied.

Editor GET projects legacy data without writing to the database. Wrap SciArg's leading reading nodes in one card with `split` and `row`, and use `stacked` and `column` for CCM. Preserve Page/Block IDs and derive stable node IDs. Write v2 only on a successful save or copy. Verify the conversion against production fixtures before rollout, including SciArg pages with more than three questions. A page that cannot be converted losslessly returns 422 and requires an explicit layout decision before migration.

## Presets and publication

Writes accept only document.presetId; selection and availability are computed read fields. Omission preserves the selection and null explicitly clears it to UNSELECTED. Copies can retain LEGACY_UNCONFIRMED. First or changed non-null IDs require catalog verification: a missing new ID returns 422, unavailable verification 503, and neither writes the document.

An unchanged selected ID may be saved with warnings if removed or temporarily unverifiable. Any chatEnabled=true page requires SELECTED before publication; all-chat-disabled courses may publish without a selection. Removed/unverifiable existing selections may still publish with warnings and the experiment may activate. Never infer or replace identifiers from profile, current frontend defaults or availability.

The first release batch validates editing, image/text cards, preview and all-chat-disabled publication. Enable v2 student courses with chat only after second-batch preset/chat/replacement acceptance. This is a release gate, not another API.

## Images and resource storage

Media multipart retains content and adds optional purpose=material-image; omission retains generic-media behavior. Material images allow JPEG/PNG/WebP, at most 10 MiB and 40 decoded megapixels, checked using actual decoding. Reject SVG/HTML. Material-image creation returns MaterialImageResource with controlled url, MIME, dimensions and sizeBytes; generic uploads retain MediaContent.

Reads retain session/CORS checks. Images return inline disposition, correct MIME/Length and nosniff. Editor resources exclude storage paths, bytes, correct answers and student submissions. Coordinate staged media storage with operation records so retries return the same resource ID; backend cleanup handles failures. Wait at least seven days before collecting orphans and scan PageBlock/context/unfinished-operation references. Course deletion must not immediately cascade into resource deletion.

## Bound course chats

The general-chat creation response renames `chatID` to `chatId`. For a staggered rollout, deploy frontend readers that accept `chatId ?? chatID` before deploying the backend response change. Remove the fallback after the rollout.

A binding is unique by user+experiment+course+page. GET lookup never writes. Chat and binding creation commit together; racing creators receive the same ID without orphan chats. Look up on page entry and create only before the first message. Do not move old unbound conversations into new bound chats.

Every course-chat send/retry/regeneration resolves the bound course preset and rechecks write access. After completion/archival, lookup and owned history remain readable, while creation/message acceptance returns COURSE_CHAT_READ_ONLY. Previously accepted generation may finish and persist after releasing DB locks; never hold locks while waiting for SciLLM.

Failures known before 201 use HTTP 409/503. Failures discovered afterward use SSE error.code and persist the same Message.errorCode. Only an agreed structured upstream signal identifies preset removal; do not interpret arbitrary 400/detail text. Per-turn prompt/preset versioning and multiple formal attempts in the same experiment are outside this scope.

## Errors and upstream integration

Errors use application/problem+json and existing summer ProblemDetail fields. Generic 400/401/403/404/500 keep summer types; new business failures use `type=urn:sciedu:problem:<kind>`. Clients branch on HTTP status/type, not detail. Error detail starts lowercase without trailing punctuation.

Current summer v1.0.0-test has no code/currentRevision/issues extensions; this contract does not require them. On a revision conflict, GET editor for comparison without automatically overwriting local changes. SSE code and warnings.code are separate declared data fields, not ProblemDetail extensions.

Remaining Backend/SciLLM integration points:

- Catalog access credentials, complete built-in/custom listing and consistency with the execution environment; prefer existing SciLLM GET /admin/presets.
- A reliable unknown-preset response, with HTTP 400 plus PRESET_NOT_FOUND as a candidate only. Do not implement detail-string matching as a reliable substitute.
- Evidence for historical course usage and preset backfill, applying the confirmed conservative policy instead of current defaults.

## Verification

```sh
pnpm run check:materials
pnpm run yaak
pnpm exec prism mock tsp-output/schema/openapi.1.0.0.yaml --port 4018 --host 127.0.0.1
# In another terminal:
node scripts/verify-material-editor-contract.mjs http://127.0.0.1:4018
```

Checks cover six new and 38 affected existing successes/auth/idempotency/error media types, English API entry points, privacy, origin/main compatibility and positive/negative JSON Schema cases. Prism selects declared 422 for schema failures on operations that provide it; backend malformed requests or missing headers still follow the documented 400 contract. Backend integration tests must verify reference graphs, actual authorization, atomic transactions, permanent locks, image limits and real SciLLM behavior.

# Peer Discussion API v1

Peer discussion gives the students in one experiment group a separate conversation on each enabled material page. All routes below use the `access_token` session cookie. In the tables, `P` stands for `/api/experiments/{experimentId}/peer-chat`.

## Researcher setup and group management

EXPERIMENTER and ADMIN use the existing experiment create and update operations. For example, these fields can accompany the required grading fields in `configuration`:

```json
{
  "peerChatEnabled": true,
  "peerChatGroupSize": 2,
  "peerChatIdentityMode": "PSEUDONYM"
}
```

New and legacy experiments default to disabled, groups of two, and pseudonyms. A full experiment PUT preserves each omitted peer setting. For each discussion page, set `presentation.peerChatEnabled: true` and `presentation.chatEnabled: false` in the material editor. An omitted page flag defaults to false. Enabling both modes fails the entire editor save with `422 INVALID_PRESENTATION`. A course containing only peer discussions can publish without selecting an LLM preset.

| Method and route | Result |
| --- | --- |
| GET `P/groups` | `200` with all groups, real member identities, and unassigned participants |
| POST `P/groups/randomize` | `200` with the complete replacement roster |
| POST `P/groups` | `201` with the empty group created from e.g. `{"name":"Lab partners"}` |
| PUT `P/groups/{groupId}/members/{userId}` | `204` after assignment or move, including a repeated assignment |
| DELETE `P/groups/{groupId}` | `204` after deletion and release of all members into the unassigned pool |

Roster writes require enabled discussion and DRAFT or SCHEDULED before first activation. Randomization replaces manual edits, shuffles participants, and distributes the remainder evenly among the full groups. Seven students with a target of two form groups of two, two and three. A smaller nonempty cohort forms one group. New participants stay unassigned until placed manually or included in a new randomization. Disabling discussion suspends group writes and student access. Re-enabling it restores the prepared roster.

Activation and roster edits share one transaction boundary. Activation with peer discussion enabled returns `409 ASSIGNMENT_CONFLICT` if anyone is unassigned or any group contains fewer than two students. The first successful activation freezes membership and identity settings. A later participant addition receives no room. Removal revokes active participant access and preserves original membership for historical reads and exports. Rolling the status back retains the freeze.

## Student room, reach and unread workflows

| Method and route | Result |
| --- | --- |
| GET `/api/me/peer-chat/experiments` | Paginated COMPLETED and ARCHIVED experiments accessible to the original member |
| GET `P/me/rooms` | Room labels, per-room and experiment-wide unread flags, and a snapshot event cursor |
| GET `P/me/rooms/{pageId}` | Roster, unread count, write permission, latest 50 messages and a matching event cursor |
| GET `P/me/rooms/{pageId}/messages` | Newest batch or older messages using `cursor` and `limit` (1–100, default 50) |
| POST `P/me/rooms/{pageId}/messages` | `201` with the committed message, its server timestamp and caller-specific sender projection |
| PUT `P/me/rooms/{pageId}/read-position` | `204` after advancing through the supplied `messageId` |
| GET `P/me/events` | ACTIVE-only SSE stream. Optional `pageId` selects the room currently being viewed |

The server derives the student's group from the session and experiment. It checks experiment state, membership, the course assignment and the page flag on every relevant operation and during event delivery. During ACTIVE the caller must also be a current participant. The history index uses original membership in COMPLETED and ARCHIVED, so students can reopen the discussion by course and page title even when the course player is unavailable. DRAFT and SCHEDULED grant no student room access. The historical view can update the student's private read position. Messages remain immutable.

On page entry during ACTIVE, call `PUT /api/progress/me/pages/{pageId}/reach`. Setting `reachedAt` for the first time, either via reach or completion, commits exactly one arrival event for an eligible group member. The roster exposes only `reachedThisPage` for progress. Display “尚未做到這一頁” while false. Recipients viewing the page can show a localized arrival notification when it becomes true.

Keep “本對話會被老師／研究者查看” visible in the room. Apply the same identity projection to send responses, history, rosters and events. In REAL_NAME mode, `displayName` comes from `users.name`. In PSEUDONYM mode, each group member has a stable alias such as “組員 A” across that group's pages. Use `isSelf` to label the caller's messages “我”. Student payloads only expose group-scoped member IDs.

Send `{"content":"How did you get that result?"}` during ACTIVE. The limit is 1,000 Unicode code points, including whitespace. Empty and whitespace-only input returns `400`. The bucket for each student and room starts with five tokens and replenishes one every two seconds up to capacity. A sixth immediate send returns `429` with an integer `Retry-After` in seconds. Display “傳送太快，請稍候”. Completion or archival makes sending return `409`.

Opening a room or receiving a push keeps the read position unchanged. After displaying messages, PUT the last viewed message ID. The server advances by room commit order and counts only later messages from other members. Repeated or older acknowledgments succeed. Updates are private to the caller. The open room displays the count. The navigation bar uses `hasUnread` to show a dot.

## Initial subscription, replay and page changes

1. On a discussion page, open the room and render its snapshot. The latest messages, roster, unread count and `eventCursor` reflect one committed position. For earlier messages, follow `messages.nextCursor` until null. Each batch is in ascending room commit order and the continuation moves toward older history.
2. Subscribe to `P/me/events?pageId={pageId}&after={eventCursor}`. On other pages, start from the room index cursor and omit `pageId`. The navigation subscription receives only the caller's unread flag. A selected room also receives `message.created`, `member.reached` for other members, and its current unread count on `unread.changed`.
3. Process unnamed SSE frames in order. The wire `id` is an opaque durable cursor. Each emitted data frame has a distinct resumable position, even if one transaction produces multiple frames. Merge history, POST responses, and pushed messages by `messageId`. A navigation event looks like this on the wire:

   ```text
   id: event-104
   data: {"type":"unread.changed","hasUnread":true}

   ```

4. On reconnect, use `Last-Event-ID` from the last processed frame. It takes precedence over the initial `after` query. The server replays all eligible events strictly after that position and continues live without a gap. On a page change, close the previous subscription, fetch a fresh destination snapshot, then open a new subscription from its cursor. A malformed, foreign or future cursor returns `400`.
5. On leaving ACTIVE, the server closes the stream. Refresh the room or historic index for the final state, including any messages committed before completion. Single-instance v1 requires durable event positions and message history across process restarts. Cross-instance live fan-out is outside the v1 deployment contract.

## Researcher monitoring and exports

| Method and route | Result |
| --- | --- |
| GET `P/groups/{groupId}/rooms` | Enabled pages for the selected group, including empty rooms |
| GET `P/groups/{groupId}/rooms/{pageId}/messages` | Cursor-paginated messages with the sender's account ID and real name |
| GET `P/export` | All messages in one COMPLETED or ARCHIVED experiment |

EXPERIMENTER and ADMIN can browse and refresh rooms during ACTIVE, COMPLETED or ARCHIVED. Refresh the newest history page to see new messages. The export endpoint negotiates `application/json` (default) or `text/csv` through `Accept`. An unsupported representation returns `406`. Earlier experiment states return `409`. Errors use `application/problem+json`.

Both formats contain one row per message in ascending `created_at`, then `message_id` order. The JSON body is an array. The UTF-8 CSV uses the following header, preserves line breaks in quoted fields, and doubles embedded quotes. An empty export returns an empty JSON array or the CSV header alone.

```csv
message_id,experiment_id,group_id,group_name,course_id,page_id,page_title,sender_user_id,sender_name,content,created_at
```

Export the sender's account ID and real name in either identity mode. The timestamp is server-assigned ISO 8601 with a timezone. The researcher handles any de-identification.

## Peer discussion verification

Run `pnpm run check:peer-chat` and `pnpm run check:materials`. With the local Prism mock running as described above, run `node scripts/verify-peer-chat-contract.mjs http://127.0.0.1:4018`. The schema and mock checks cover the wire contract. Backend integration acceptance also requires the following scenarios.

| Scenario | Expected observation |
| --- | --- |
| Activation races a move, participant addition, or configuration update | Activation validates exactly the roster it freezes. An invalid roster returns 409. A later move or settings change cannot alter the frozen record, even after a status rollback. |
| Another group or experiment supplies a page, cursor, or read-position message ID | No message, arrival, count or account identity crosses the boundary. A student cannot use the researcher endpoints. A disabled page yields no room or events. |
| Explicit reach, completion-first, and repeated or simultaneous calls | One durable first arrival reaches other members viewing this room. Later visits emit none. A refresh shows the same reached flag. |
| One student sends six messages immediately, then waits two seconds | Five sends succeed, the sixth returns 429, and one further send succeeds after refill. Other rooms and other students have independent buckets. |
| A message commits between room load and subscription, or while disconnected across a server restart | Replay joins the live feed in order. Each committed message appears once after merging by ID. Navigation receives only the unread change. |
| Two tabs acknowledge newer and older messages in reverse order | The private read position moves forward. The count excludes the caller's own sends and other students receive no read receipt. |
| A completed experiment is archived | Original members can find and read their discussions. Sends and live subscriptions return 409. Staff can download matching JSON and CSV records, including multiline and quoted text, under real identities. |
