import "@typespec/http";
import "../main.tsp";

using Http;
using SciEdu;

@tag("Peer Discussion")
@useAuth(SciEdu.Auth.SessionCookieAuth)
@doc("Experiment-scoped peer discussion. Student rooms use the caller's group and an enabled page of an assigned course. Researchers use the management routes with EXPERIMENTER or ADMIN access.")
namespace SciEdu.PeerChat;

/** Plain text containing at least one non-whitespace character. Length counts Unicode code points, including whitespace. */
@minLength(1)
@maxLength(1000)
@pattern("[^\\s\\u0085]")
scalar MessageText extends string;

/** Opaque position in a student's durable experiment event feed, including a position for an empty feed. */
@minLength(1)
scalar EventCursor extends string;

/** Opaque continuation for one room's message history and authorization scope. */
@minLength(1)
scalar HistoryCursor extends string;

@minLength(1)
@maxLength(200)
@pattern("\\S")
scalar GroupName extends string;

/** Real participant identity for group management, researcher history and export. */
model ResearchParticipant {
  userId: uuid;
  name: string;
  ...Record<never>;
}

/** The complete prepared or frozen membership of one group. */
model Group {
  groupId: uuid;
  name: GroupName;
  members: ResearchParticipant[];
}

/** Complete experiment roster, including students who have no assigned group. */
model Roster {
  groups: Group[];
  unassignedParticipants: ResearchParticipant[];
}

/** Display name of a new, initially empty group. */
model CreateGroupRequest {
  name: GroupName;
  ...Record<never>;
}

/** Identity as seen by the authenticated student. memberId is an opaque group-scoped UUID, distinct from the account ID. */
model StudentIdentity {
  memberId: uuid;

  @doc("The real name or a stable group alias according to the frozen identity mode. Clients label isSelf messages locally.")
  displayName: string;

  isSelf: boolean;
  ...Record<never>;
}

/** Student roster projection for the requested page. Reaching a page persists across visits. */
model RoomMember {
  ...StudentIdentity;
  reachedThisPage: boolean;
}

/** Page and course labels sufficient to navigate a discussion after the experiment ends. */
model RoomReference {
  groupId: uuid;
  courseId: uuid;
  courseTitle: string;
  pageId: uuid;
  pageTitle: string;
}

/** Immutable message stored in exactly one experiment, group and page. */
model MessageFields {
  messageId: uuid;
  experimentId: uuid;
  groupId: uuid;
  pageId: uuid;
  content: MessageText;

  @doc("Server timestamp of the committed message.")
  createdAt: utcDateTime;
}

/** Message in the caller's identity projection, shared by POST, history and live events. */
model StudentMessage {
  ...MessageFields;
  sender: StudentIdentity;
  ...Record<never>;
}

/** Researcher message with the sender's real identity in either identity mode. */
model ResearchMessage {
  ...MessageFields;
  sender: ResearchParticipant;
  ...Record<never>;
}

/** A page of messages in ascending room commit order. The first request returns the most recent page. Use nextCursor to fetch older messages exclusively. */
model MessagePage<T> {
  items: T[];
  nextCursor: HistoryCursor | null;
}

/** Continuation for older history. Later inserts do not shift earlier page boundaries. */
model HistoryParameters {
  @query cursor?: HistoryCursor;

  @query
  @minValue(1)
  @maxValue(100)
  limit?: int32 = 50;
}

/** Server-computed unread counts include only other members' messages after the caller's private read position. */
@minValue(0)
scalar UnreadCount extends int32;

/** One navigation entry. Clients outside the room display a dot when hasUnread is true. */
model RoomNavigation {
  ...RoomReference;
  hasUnread: boolean;
}

/** All accessible rooms and the matching feed position from one snapshot. */
model RoomIndex {
  items: RoomNavigation[];

  @doc("Whether any room in this experiment has unread messages for the caller.")
  hasUnread: boolean;

  eventCursor: EventCursor;
}

/** The roster, private unread count, newest history page and event cursor are read from one consistent snapshot. */
model StudentRoom {
  ...RoomReference;
  members: RoomMember[];
  unreadCount: UnreadCount;

  @doc("True only while the student may send messages during ACTIVE.")
  canWrite: boolean;

  messages: MessagePage<StudentMessage>;
  eventCursor: EventCursor;
}

/** An accessible historical experiment with at least one peer discussion room. */
model PastExperiment {
  experimentId: uuid;
  name: string;
  status: "COMPLETED" | "ARCHIVED";
}

/** Paginated index of the student's completed and archived experiments with peer discussion. */
model PastExperiments {
  items: PastExperiment[];
  totalPages: int32;
  totalItems: int32;
  currentPage: int32;
  pageSize: int32;
  hasNextPage: boolean;
}

/** The server derives the sender, experiment, group, page and timestamp. */
@example(#{ content: "What did you observe when the light changed?" })
model SendMessageRequest {
  content: MessageText;
  ...Record<never>;
}

/** Last message the caller viewed in this room. */
model ReadPositionRequest {
  messageId: uuid;
  ...Record<never>;
}

/** A committed message for the selected room, projected for this subscriber. */
model MessageCreated {
  type: "message.created";
  message: StudentMessage;
  ...Record<never>;
}

/** First arrival by another member on the selected page. */
model MemberReached {
  type: "member.reached";
  pageId: uuid;
  member: {
    ...OmitProperties<RoomMember, "isSelf" | "reachedThisPage">;
    isSelf: false;
    reachedThisPage: true;
  };
  ...Record<never>;
}

/** Private unread state after a message or read-position change. Outside a room only the experiment-wide dot is sent. */
model UnreadChanged {
  type: "unread.changed";
  hasUnread: boolean;

  @doc("Present when a page is selected. The count belongs to that room.")
  roomUnreadCount?: UnreadCount;

  ...Record<never>;
}

/** The JSON data field of an unnamed SSE frame. Its id field on the wire carries the durable event cursor. */
@discriminated(#{ envelope: "none", discriminatorPropertyName: "type" })
union StreamEvent {
  `message.created`: MessageCreated,
  `member.reached`: MemberReached,
  `unread.changed`: UnreadChanged,
}

/** One row per committed message, using identical field names in the CSV header and JSON objects. */
model ExportRow {
  message_id: uuid;
  experiment_id: uuid;
  group_id: uuid;
  group_name: string;
  course_id: uuid;
  page_id: uuid;
  page_title: string;
  sender_user_id: uuid;
  sender_name: string;
  content: MessageText;
  created_at: utcDateTime;
  ...Record<never>;
}

model Success<Status extends integer, T> {
  @statusCode statusCode: Status;
  @body body: T;
}

alias ReadErrors = SciEdu.Materials.ReadErrors;
alias StateConflict = SciEdu.Materials.StandardErrorResponse<
  409,
  SciEdu.Conflict
>;
alias RateLimitResponse = {
  @statusCode statusCode: 429;
  @header("Content-Type") contentType: "application/problem+json";

  @doc("Whole seconds, rounded up, until the next token is available.")
  @header("Retry-After")
  @minValue(1)
  retryAfter: int32;

  @body error: SciEdu.Materials.MaterialProblem<
    429,
    "urn:sciedu:problem:PEER_CHAT_RATE_LIMITED"
  >;
};

/** EXPERIMENTER and ADMIN group management. Every mutation requires enabled peer discussion and DRAFT or SCHEDULED before first activation, otherwise 409. Serialize mutations with activation. */
@route("/experiments/{experimentId}/peer-chat/groups")
interface Groups {
  /** Return groups, their members and unassigned participants. EXPERIMENTER or ADMIN. Disabling peer discussion preserves this prepared roster. */
  @get list(@path experimentId: uuid): Success<200, Roster> | ReadErrors;

  /** Create an empty named group for this experiment. Requires EXPERIMENTER or ADMIN and an editable peer roster. */
  @post create(
    @path experimentId: uuid,
    @body body: CreateGroupRequest,
  ): Success<201, Group> | ReadErrors | StateConflict;

  /** Shuffle all current participants and atomically replace the prepared roster. Form full groups of the configured size, then distribute remaining students as evenly as possible. A nonempty cohort smaller than the target forms one group. Zero participants produce zero groups. Seven students with a target of two form groups of two, two and three. Requires EXPERIMENTER or ADMIN and an editable peer roster. */
  @post
  @route("/randomize")
  randomize(@path experimentId: uuid): Success<
    200,
    Roster
  > | ReadErrors | StateConflict;

  /** Delete this experiment's group and return its members to the unassigned pool in one operation. Requires EXPERIMENTER or ADMIN and an editable peer roster. */
  @delete
  @route("/{groupId}")
  remove(
    @path experimentId: uuid,
    @path groupId: uuid,
  ): NoContentResponse | ReadErrors | StateConflict;

  /** Assign or move a current experiment participant into this group atomically. A repeated assignment succeeds with 204. Group and participant must belong to this experiment. Requires EXPERIMENTER or ADMIN and an editable peer roster. */
  @put
  @route("/{groupId}/members/{userId}")
  assign(
    @path experimentId: uuid,
    @path groupId: uuid,
    @path userId: uuid,
  ): NoContentResponse | ReadErrors | StateConflict;
}

@route("/me/peer-chat/experiments")
interface StudentHistory {
  /** List COMPLETED and ARCHIVED peer discussions accessible through the student's original group, newest experiment first. Independent of the current ACTIVE experiment and course player. */
  @get list(
    @query @minValue(1) page?: int32 = 1,

    @query
    @minValue(1)
    @maxValue(100)
    pageSize?: int32 = 20,
  ): Success<200, PastExperiments> | ReadErrors;
}

/** STUDENT access requires enabled discussion and membership of the frozen group. For every page, verify its course is assigned to this experiment and peer discussion is enabled on the page. ACTIVE access requires current participation; COMPLETED and ARCHIVED use original membership and are read-only for conversation content. */
@route("/experiments/{experimentId}/peer-chat/me")
interface StudentDiscussion {
  /** List the authenticated student's rooms and unread dots in ACTIVE, COMPLETED or ARCHIVED. Use eventCursor to start the navigation feed during ACTIVE. */
  @get
  @route("/rooms")
  listRooms(@path experimentId: uuid): Success<200, RoomIndex> | ReadErrors;

  /** Open the student's group discussion for this page, including members' first-reach flags, unread count and the newest 50 messages. During ACTIVE, subscribe after eventCursor. Completed and archived rooms return canWrite=false. Opening a room does not mark messages read or the page reached. */
  @get
  @route("/rooms/{pageId}")
  room(@path experimentId: uuid, @path pageId: uuid): Success<
    200,
    StudentRoom
  > | ReadErrors;

  /** Read the student's group messages for this enabled page, including after completion and archival. Omit cursor for the newest batch. A continuation for another room is invalid. */
  @get
  @route("/rooms/{pageId}/messages")
  history(
    @path experimentId: uuid,
    @path pageId: uuid,
    ...HistoryParameters,
  ): Success<200, MessagePage<StudentMessage>> | ReadErrors;

  /** Append an immutable plain-text message during ACTIVE and return it after commit. Empty, whitespace-only or oversized text returns 400. A bucket per student and room holds five tokens and refills one every two seconds. Exhaustion returns 429 with Retry-After. COMPLETED and ARCHIVED return 409. Recheck authorization and state at acceptance. */
  @post
  @route("/rooms/{pageId}/messages")
  send(
    @path experimentId: uuid,
    @path pageId: uuid,
    @body body: SendMessageRequest,
  ):
    | Success<201, StudentMessage>
    | ReadErrors
    | StateConflict
    | RateLimitResponse;

  /** Advance only this student's private read position to a message in this room. Older or repeated positions succeed with 204. A missing or cross-room message returns 404. Available wherever the caller can read history and never publishes read receipts. */
  @put
  @route("/rooms/{pageId}/read-position")
  markRead(
    @path experimentId: uuid,
    @path pageId: uuid,
    @body body: ReadPositionRequest,
  ): NoContentResponse | ReadErrors;

  /** Subscribe during ACTIVE. Start with after from a room or navigation snapshot. On reconnect Last-Event-ID takes precedence over after. Replay strictly after that cursor, then deliver live events in commit order without a gap. With neither cursor, start at the current feed head. Invalid, foreign or future cursors return 400. With pageId deliver messages and first arrivals for that room plus private unread changes. Without pageId deliver only unread changes. Reauthorize during delivery and close on loss of access or exit from ACTIVE. Historical subscriptions return 409. */
  @get
  @route("/events")
  events(
    @path experimentId: uuid,
    @query pageId?: uuid,
    @query after?: EventCursor,
    @header("Last-Event-ID") lastEventId?: EventCursor,
  ): {
    @statusCode statusCode: 200;
    @header("Content-Type") contentType: "text/event-stream";
    @header("Cache-Control") cacheControl: "no-cache";
    @body body: StreamEvent;
  } | ReadErrors | StateConflict;
}

/** Researcher browsing and whole-experiment exports. */
@route("/experiments/{experimentId}/peer-chat")
interface ResearchDiscussion {
  /** List enabled pages for this experiment's group during ACTIVE, COMPLETED or ARCHIVED, including rooms without messages. Requires EXPERIMENTER or ADMIN. */
  @get
  @route("/groups/{groupId}/rooms")
  rooms(@path experimentId: uuid, @path groupId: uuid): Success<
    200,
    RoomReference[]
  > | ReadErrors | StateConflict;

  /** Read one group's page history with real sender identities during ACTIVE, COMPLETED or ARCHIVED. Refresh the first page for recent messages. Requires EXPERIMENTER or ADMIN. */
  @get
  @route("/groups/{groupId}/rooms/{pageId}/messages")
  history(
    @path experimentId: uuid,
    @path groupId: uuid,
    @path pageId: uuid,
    ...HistoryParameters,
  ): Success<200, MessagePage<ResearchMessage>> | ReadErrors | StateConflict;

  /** Download every message in a COMPLETED or ARCHIVED experiment in ascending created_at, then message_id order. Requires EXPERIMENTER or ADMIN. Negotiate application/json (default) or text/csv with Accept; unsupported representations return 406. CSV is UTF-8 with a header row and quoted fields for commas, quotes or line breaks. Both formats use real names and server timestamps with a UTC offset. Earlier experiment states return 409. */
  @get
  @route("/export")
  @opExample(
    #{
      returnType: #{
        statusCode: 200,
        contentType: "text/csv",
        body: "message_id,experiment_id,group_id,group_name,course_id,page_id,page_title,sender_user_id,sender_name,content,created_at\r\n",
      },
    },
    #{ title: "Completed experiment with no messages" }
  )
  exportMessages(@path experimentId: uuid):
    | Success<200, ExportRow[]>
    | {
        @statusCode statusCode: 200;
        @header("Content-Type") contentType: "text/csv";
        @body body: string;
      }
    | ReadErrors
    | StateConflict
    | SciEdu.Materials.ErrorResponse<406, "urn:sciedu:problem:NOT_ACCEPTABLE">;
}
