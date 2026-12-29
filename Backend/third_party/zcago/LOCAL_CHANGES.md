Local fork of github.com/amrakk/zcago v0.3.0 (MIT, see LICENSE).

- Pass the HTTP client through WebSocket dialing and attach chat.zalo.me cookies only to allowlisted Zalo socket hosts. Reject redirects.
- Expose sync control events for explicitly requested phone transfers and route offline control commands.
- Normalize numeric message IDs and counters without floating-point conversion.
- Preserve complete attachment objects, including additional photo URL fields.
- Decode history pages per message and expose the server's pagination flag and invalid-record status.
- Use the documented initial history cursor and retain the distinction between user and group responses.
- Stream multipart uploads with two workers, hash files during reads and validate upload IDs and URLs.
- Register upload watches before dispatch and bound callback waits by cancellation and timeout.
- Reject oversized as well as truncated upload sources before submitting the final chunk; validate the declared chunk layout.
- Retain a bounded rolling window of early callbacks rather than cancelling on unrelated events; bind the watch to the returned file ID as soon as the final HTTP response identifies it.
