const assert = require("node:assert/strict");
const test = require("node:test");
const {
  fallbackOccurrenceForRect,
  prependOverlappingMessages
} = require("../Sources/MessengerNative/Integration/MessengerWeb/Resources/message-identity.js");

const rect = (left, top, width = 240, height = 42) => ({ left, top, width, height });

test("duplicate DOM representations at the same visible position reuse their occurrence", () => {
  const positions = new Map();

  assert.equal(fallbackOccurrenceForRect(positions, "same message", rect(100, 120)), 0);
  assert.equal(fallbackOccurrenceForRect(positions, "same message", rect(100.6, 119.4)), 0);
});

test("identical text at different positions remains a separate message", () => {
  const positions = new Map();

  assert.equal(fallbackOccurrenceForRect(positions, "same message", rect(100, 120)), 0);
  assert.equal(fallbackOccurrenceForRect(positions, "same message", rect(100, 168)), 1);
});

test("occurrences are counted independently for different message keys", () => {
  const positions = new Map();

  assert.equal(fallbackOccurrenceForRect(positions, "first", rect(100, 120)), 0);
  assert.equal(fallbackOccurrenceForRect(positions, "second", rect(100, 120)), 0);
});

test("virtualized older windows are stitched before their shared message", () => {
  const accumulated = [{id: "m3"}, {id: "m4"}, {id: "m5"}];
  const previous = [{id: "m3"}, {id: "m4"}];
  const current = [{id: "m1"}, {id: "m2"}, {id: "m3"}, {id: "m4"}];

  const result = prependOverlappingMessages(accumulated, previous, current);

  assert.equal(result.connected, true);
  assert.deepEqual(result.messages.map((message) => message.id), ["m1", "m2", "m3", "m4", "m5"]);
});

test("virtualized windows without an overlap are never ordered by guess", () => {
  const accumulated = [{id: "m3"}, {id: "m4"}];
  const previous = [{id: "m3"}, {id: "m4"}];
  const current = [{id: "m1"}, {id: "m2"}];

  const result = prependOverlappingMessages(accumulated, previous, current);

  assert.equal(result.connected, false);
  assert.equal(result.messages, accumulated);
});

test("overlapping window refreshes message data without duplicating IDs", () => {
  const accumulated = [{id: "m3", text: "old"}, {id: "m4"}];
  const previous = [{id: "m3"}, {id: "m4"}];
  const current = [{id: "m2"}, {id: "m3", text: "updated"}, {id: "m4"}];

  const result = prependOverlappingMessages(accumulated, previous, current);

  assert.deepEqual(result.messages, [
    {id: "m2"}, {id: "m3", text: "updated"}, {id: "m4"}
  ]);
});
