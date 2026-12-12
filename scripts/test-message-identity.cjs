const assert = require("node:assert/strict");
const test = require("node:test");
const { fallbackOccurrenceForRect } = require("../Sources/MessengerNative/Integration/MessengerWeb/Resources/message-identity.js");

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
