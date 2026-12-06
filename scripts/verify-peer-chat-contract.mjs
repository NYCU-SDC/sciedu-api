import assert from "node:assert/strict";
import fs from "node:fs";
import yaml from "js-yaml";
import Ajv2020 from "ajv/dist/2020.js";
import addFormats from "ajv-formats";

const read = (path) => fs.readFileSync(new URL(path, import.meta.url), "utf8");
const spec = yaml.load(read("../tsp-output/schema/openapi.1.0.0.yaml"));
const ajv = new Ajv2020({ strict: false, allErrors: true });
addFormats(ajv);
ajv.addFormat("int32", { type: "number", validate: Number.isInteger });
ajv.addFormat("int64", { type: "number", validate: Number.isInteger });

const base = "/api/experiments/{experimentId}/peer-chat";
const groups = base + "/groups";
const rooms = base + "/me/rooms";
const messages = rooms + "/{pageId}/messages";
const past = "/api/me/peer-chat/experiments";
const operations = [
  ["get", groups, 200], ["post", groups, 201], ["post", groups + "/randomize", 200],
  ["delete", groups + "/{groupId}", 204], ["put", groups + "/{groupId}/members/{userId}", 204],
  ["get", past, 200], ["get", rooms, 200], ["get", rooms + "/{pageId}", 200],
  ["get", messages, 200], ["post", messages, 201], ["put", rooms + "/{pageId}/read-position", 204],
  ["get", base + "/me/events", 200], ["get", groups + "/{groupId}/rooms", 200],
  ["get", groups + "/{groupId}/rooms/{pageId}/messages", 200], ["get", base + "/export", 200],
];
const operation = (method, path) => spec.paths[path]?.[method];
for (const [method, path, status] of operations) {
  const op = operation(method, path);
  assert.ok(op?.responses[status], method + " " + path + " missing success " + status);
  assert.ok(op.description);
  assert.ok(op.security.some((entry) => Object.keys(entry).some((key) => {
    const scheme = spec.components.securitySchemes[key];
    return scheme.in === "cookie" && scheme.name === "access_token";
  })), method + " " + path + " requires session authentication");
  for (const code of [400, 401, 403, 404, 500]) assert.ok(op.responses[code]);
  for (const [code, response] of Object.entries(op.responses)) {
    if (+code >= 400) assert.deepEqual(Object.keys(response.content), ["application/problem+json"]);
  }
}
const send = operation("post", messages);
const rateLimit = send.responses[429];
assert.ok(rateLimit.headers["Retry-After"].required);
assert.equal(rateLimit.headers["Retry-After"].schema.minimum, 1);
assert.ok(send.responses[409]);
const stream = operation("get", base + "/me/events");
const eventCursor = "#/components/schemas/PeerChat.EventCursor";
for (const [name, location] of [["Last-Event-ID", "header"], ["after", "query"]]) {
  assert.ok(stream.parameters.some((p) => p.name === name && p.in === location && p.schema.$ref === eventCursor));
}
assert.ok(stream.parameters.some((p) => p.in === "query" && p.name === "pageId" && !p.required));
const reference = (schema) => schema.$ref.split("/").slice(1).reduce((v, key) => v[key], spec);
const json = (op, status) => op.responses[status].content["application/json"].schema;
for (const path of [rooms, rooms + "/{pageId}"]) {
  const schema = reference(json(operation("get", path), 200));
  assert.ok(schema.required.includes("eventCursor"));
  assert.equal(schema.properties.eventCursor.$ref, eventCursor);
}

let cases = 0;
function check(label, schema, value, expected = true) {
  const validate = ajv.compile({ components: spec.components, ...schema });
  assert.equal(validate(value), expected, label + ": " + ajv.errorsText(validate.errors));
  cases++;
}
const model = (name) => ({ $ref: "#/components/schemas/" + name });
const request = (op) => op.requestBody.content["application/json"].schema;
const grading = { maxAttempts: 1, allowRetry: false, showScore: true, showExplanations: false,
  gradingMode: "MANUAL", correctAnswerReleaseMode: "NEVER" };
const experiment = { name: "Light and color", scheduledStartAt: "2026-12-10T09:00:00Z",
  scheduledEndAt: "2026-12-10T10:00:00Z", configuration: grading };
for (const op of [operation("post", "/api/experiments"), operation("put", "/api/experiments/{id}")]) {
  const schema = request(op);
  check("legacy experiment write", schema, experiment);
  check("partial peer settings", schema, { ...experiment, configuration: { ...grading, peerChatIdentityMode: "REAL_NAME" } });
  check("invalid group size", schema, { ...experiment, configuration: { ...grading, peerChatGroupSize: 1 } }, false);
  check("invalid identity mode", schema, { ...experiment, configuration: { ...grading, peerChatIdentityMode: "EMAIL" } }, false);
}
for (const [field, value] of Object.entries({ peerChatEnabled: false, peerChatGroupSize: 2, peerChatIdentityMode: "PSEUDONYM" })) {
  assert.equal(spec.components.schemas["Experiments.CreateExperimentConfiguration"].properties[field].default, value);
  assert.equal(spec.components.schemas["Experiments.UpdateExperimentConfiguration"].properties[field].default, undefined);
  assert.ok(spec.components.schemas["Experiments.ExperimentConfiguration"].required.includes(field));
}

const fixture = JSON.parse(read("../docs/examples/material-editor.json")).general;
const editor = operation("put", "/api/courses/{id}/editor");
for (const chatEnabled of [false, true]) {
  for (const peerChatEnabled of [undefined, false, true]) {
    const input = structuredClone(fixture);
    const page = input.document.pages[0].presentation;
    page.chatEnabled = chatEnabled;
    if (peerChatEnabled === undefined) delete page.peerChatEnabled;
    else page.peerChatEnabled = peerChatEnabled;
    check("editor chat mode combination", request(editor), input, !(chatEnabled && peerChatEnabled));
  }
}

const student = { memberId: "00000000-0000-4000-8000-000000000001", displayName: "Member B", isSelf: false };
const id = "00000000-0000-4000-8000-000000000002";
const sender = { userId: id, name: "Alice" };
const message = { messageId: id, experimentId: id, groupId: id, pageId: id, content: "I observed blue light.",
  sender: student, createdAt: "2026-12-10T09:02:00Z" };
const historyPage = (item) => ({ items: [item], nextCursor: null });
const researchHistory = operation("get", groups + "/{groupId}/rooms/{pageId}/messages");
const researcherMessage = { ...message, sender };
check("student send result", json(send, 201), message);
check("student history", json(operation("get", messages), 200), historyPage(message));
check("researcher history", json(researchHistory, 200), historyPage(researcherMessage));
check("researcher cannot get aliases in place of accounts", json(researchHistory, 200), historyPage(message), false);
check("student history cannot include real user IDs", json(operation("get", messages), 200),
  historyPage({ ...message, sender: { ...student, userId: id } }), false);
const member = { ...student, reachedThisPage: true };
const roomSnapshot = { groupId: id, courseId: id, courseTitle: "Optics", pageId: id, pageTitle: "Light",
  members: [member], unreadCount: 1, canWrite: false, messages: historyPage(message), eventCursor: "event-104" };
const roomSchema = json(operation("get", rooms + "/{pageId}"), 200);
check("historical room snapshot", roomSchema, roomSnapshot);
check("historical snapshot protects sender identity", roomSchema, { ...roomSnapshot, messages: historyPage(researcherMessage) }, false);
for (const status of ["COMPLETED", "ARCHIVED", "ACTIVE"]) {
  check("historical index " + status, model("PeerChat.PastExperiment"), { experimentId: id, name: "Optics", status }, status !== "ACTIVE");
}
const event = stream.responses[200].content["text/event-stream"].schema;
check("message event", event, { type: "message.created", message });
check("event strips account identity", event, { type: "message.created", message: researcherMessage }, false);
check("first arrival", event, { type: "member.reached", pageId: id, member });
check("no false arrival", event, { type: "member.reached", pageId: id, member: { ...member, reachedThisPage: false } }, false);
check("no detailed progress", model("PeerChat.RoomMember"), { ...member, reachedAt: message.createdAt }, false);
check("navigation event", event, { type: "unread.changed", hasUnread: true });
check("selected room count", event, { type: "unread.changed", hasUnread: true, roomUnreadCount: 2 });
for (const [value, valid] of [["", false], [" \t\n\u0085\u3000", false], ["💡".repeat(1000), true], ["💡".repeat(1001), false]]) {
  check("plain-text boundary", request(send), { content: value }, valid);
}
check("server owns sender", request(send), { content: "Light", sender }, false);
check("rate limit problem", rateLimit.content["application/problem+json"].schema,
  { type: "urn:sciedu:problem:PEER_CHAT_RATE_LIMITED", status: 429, title: "Too Many Requests", detail: "wait for the next token" });

const download = operation("get", base + "/export");
assert.ok(download.responses[406] && download.responses[409]);
const formats = download.responses[200].content;
assert.deepEqual(Object.keys(formats).sort(), ["application/json", "text/csv"]);
const exportRow = { message_id: id, experiment_id: id, group_id: id, group_name: "Lab partners", course_id: id,
  page_id: id, page_title: "Light and color", sender_user_id: id, sender_name: "Alice",
  content: 'Blue, then "green".\nTry again.', created_at: message.createdAt };
check("JSON export", formats["application/json"].schema, [exportRow]);
check("empty export", formats["application/json"].schema, []);
for (const field of Object.keys(exportRow)) {
  const missingField = { ...exportRow };
  delete missingField[field];
  check("required export field " + field, formats["application/json"].schema, [missingField], false);
}
assert.equal(formats["text/csv"].schema.type, "string");
const csvHeader = Object.keys(exportRow).join(",") + "\r\n";
assert.equal(Object.values(formats["text/csv"].examples)[0].value, csvHeader);
console.log(`Peer discussion checks passed: ${operations.length} operations and ${cases} schema cases.`);

const mockBase = process.argv[2];
if (mockBase) {
  let httpCases = 0;
  async function mock(method, path, status, { body, headers, prefer = status, media } = {}) {
    const response = await fetch(mockBase + path, { method, headers: {
      Cookie: "access_token=contract-test", Prefer: "code=" + prefer,
      ...(body === undefined ? {} : { "Content-Type": "application/json" }), ...headers,
    }, body: body === undefined ? undefined : JSON.stringify(body) });
    const text = await response.text();
    assert.equal(response.status, status, method + " " + path + ": " + text.slice(0, 400));
    if (media) assert.equal(response.headers.get("content-type")?.split(";")[0], media);
    httpCases++;
    return { headers: response.headers, text };
  }
  const prefix = base.replace("{experimentId}", id);
  const room = prefix + "/me/rooms/" + id;
  await mock("GET", past, 200);
  await mock("POST", prefix + "/groups", 201, { body: { name: "Lab partners" } });
  await mock("POST", prefix + "/groups/randomize", 200);
  await mock("PUT", prefix + "/groups/" + id + "/members/" + id, 204);
  await mock("GET", room, 200);
  const sent = await mock("POST", room + "/messages", 201, { body: { content: "Blue light" }, media: "application/json" });
  check("Prism send response", json(send, 201), JSON.parse(sent.text));
  await mock("POST", room + "/messages", 400, { body: { content: "  " }, prefer: 201, media: "application/problem+json" });
  await mock("PUT", room + "/read-position", 204, { body: { messageId: id } });
  const throttled = await mock("POST", room + "/messages", 429, { body: { content: "Another observation" }, media: "application/problem+json" });
  assert.ok(Number(throttled.headers.get("retry-after")) >= 1);
  await mock("GET", prefix + "/groups/" + id + "/rooms/" + id + "/messages?limit=101", 400, { prefer: 200 });
  const csv = await mock("GET", prefix + "/export", 200, { headers: { Accept: "text/csv" }, media: "text/csv" });
  assert.equal(csv.text, csvHeader);
  const exported = await mock("GET", prefix + "/export", 200, { headers: { Accept: "application/json" }, media: "application/json" });
  check("Prism JSON export", formats["application/json"].schema, JSON.parse(exported.text));
  const invalid = structuredClone(fixture);
  Object.assign(invalid.document.pages[0].presentation, { chatEnabled: true, peerChatEnabled: true });
  await mock("PUT", "/api/courses/" + id + "/editor", 422, { body: invalid, headers: { "Idempotency-Key": id }, prefer: 200 });
  console.log(`Prism passed ${httpCases} peer discussion HTTP cases.`);
}
