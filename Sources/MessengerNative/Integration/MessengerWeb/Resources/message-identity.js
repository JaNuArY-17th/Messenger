(function (root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) module.exports = api;
  if (root) root.__MessengerMessageIdentity = api;
})(typeof globalThis === "object" ? globalThis : this, function () {
  const RECT_FIELDS = ["left", "top", "width", "height"];
  const RECT_TOLERANCE = 1.5;

  function fallbackOccurrenceForRect(positionsByMessage, messageKey, rect) {
    const values = RECT_FIELDS.map((field) => Number(rect?.[field]));
    if (values.some((value) => !Number.isFinite(value))) {
      const existing = positionsByMessage.get(messageKey) || [];
      const occurrence = existing.length;
      positionsByMessage.set(messageKey, [...existing, null]);
      return occurrence;
    }

    const positions = positionsByMessage.get(messageKey) || [];
    const duplicate = positions.find((entry) =>
      entry && values.every((value, index) => Math.abs(value - entry.rect[index]) <= RECT_TOLERANCE)
    );
    if (duplicate) return duplicate.occurrence;

    const occurrence = positions.length;
    positions.push({ rect: values, occurrence });
    positionsByMessage.set(messageKey, positions);
    return occurrence;
  }

  return { fallbackOccurrenceForRect };
});
