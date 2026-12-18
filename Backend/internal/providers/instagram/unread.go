package instagram

import (
	"encoding/json"
	"net/http"
	"strconv"
	"time"

	"messenger-native/backend/internal/infrastructure/httpapi"

	"go.mau.fi/mautrix-meta/pkg/instameow/directtypes"
	"go.mau.fi/mautrix-meta/pkg/instameow/slidetypes"
)

// All accesses to the session's unread state are protected by runtimeState.mu.
type unreadState struct {
	incomingAt   int64
	incomingID   string
	readThrough  int64
	manualUnread bool
}

func snapshotUnread(t *slidetypes.ThreadInfo, viewer string) bool {
	if t.MarkedAsUnread {
		return true
	}
	if t.SlideMessages == nil || len(t.SlideMessages.Edges) == 0 {
		return false
	}
	m := t.SlideMessages.Edges[0].Node
	if m == nil || m.SenderFBID == 0 || strconv.FormatInt(m.SenderFBID, 10) == viewer {
		return false
	}
	for _, receipt := range t.SlideReadReceipts {
		if strconv.FormatInt(receipt.ParticipantFBID, 10) == viewer {
			return m.TimestampMS.UnixMilli() > receipt.WatermarkTimestampMS.UnixMilli()
		}
	}
	// The bridge also treats a missing viewer watermark as not yet read.
	return true
}

func (u unreadState) merge(base bool, latest int64) bool {
	if u.manualUnread {
		return true
	}
	if u.incomingAt > u.readThrough && u.incomingAt >= latest {
		return true
	}
	if u.readThrough > 0 && latest > 0 && latest <= u.readThrough {
		return false
	}
	return base
}

func (s *runtimeState) incomingLocked(thread, id string, timestamp int64) {
	if thread == "" || id == "" || timestamp <= 0 {
		return
	}
	if s.unread == nil {
		s.unread = make(map[string]unreadState)
	}
	u := s.unread[thread]
	if timestamp <= u.readThrough || timestamp < u.incomingAt || id == u.incomingID {
		return
	}
	u.incomingAt, u.incomingID = timestamp, id
	s.unread[thread] = u
}

func (s *runtimeState) unreadEventLocked(event slidetypes.ClientEvent, ownFBID, ownIGID int64) {
	d, ok := event.(*slidetypes.Delta)
	if !ok || d.ParseErr != nil {
		return
	}
	switch e := d.Data.(type) {
	case *slidetypes.NewMessageEvent:
		if e.Message == nil || e.Message.SenderFBID == 0 || e.Message.SenderFBID == ownFBID {
			return
		}
		thread := d.ThreadIGID
		if thread == "" {
			thread = e.Message.ThreadFBID
		}
		id := e.Message.MessageID
		if id == "" {
			id = e.Message.ID
		}
		s.incomingLocked(thread, id, e.Message.TimestampMS.UnixMilli())
	case *slidetypes.MarkReadEvent:
		if d.ThreadIGID == "" {
			return
		}
		if s.unread == nil {
			s.unread = make(map[string]unreadState)
		}
		u := s.unread[d.ThreadIGID]
		if ts := e.ReadTimestampMS.UnixMilli(); ts > u.readThrough {
			u.readThrough = ts
		}
		u.manualUnread = false
		s.unread[d.ThreadIGID] = u
	case *slidetypes.MarkUnreadEvent:
		if d.ThreadIGID == "" {
			return
		}
		if s.unread == nil {
			s.unread = make(map[string]unreadState)
		}
		u := s.unread[d.ThreadIGID]
		u.manualUnread = e.MarkedAsUnread
		if e.MarkedAsUnread {
			u.readThrough = 0
		}
		s.unread[d.ThreadIGID] = u
	case *slidetypes.NativePatchEvent:
		for _, op := range e.Ops {
			target := directtypes.ParsePatchPath(op.Path)
			if op.Op != "add" || target.Kind != directtypes.PatchTargetItem {
				continue
			}
			var item directtypes.Item
			if json.Unmarshal(op.Value, &item) != nil || item.UserID == 0 || item.UserID == ownIGID || item.Ignored() || item.ItemType == "action_log" {
				continue
			}
			s.incomingLocked(target.ThreadID, item.ItemID, item.Timestamp.Time.UnixMilli())
		}
	}
}

func (s *runtimeState) applyUnreadLocked(t *slidetypes.ThreadInfo, item *thread) {
	u := s.unread[t.ThreadID]
	var latest int64
	if t.SlideMessages != nil && len(t.SlideMessages.Edges) > 0 && t.SlideMessages.Edges[0].Node != nil {
		latest = t.SlideMessages.Edges[0].Node.TimestampMS.UnixMilli()
	}
	item.Unread = u.merge(item.Unread, latest)
}

type unreadSnapshot struct {
	base   bool
	latest int64
}

func makeUnreadSnapshot(t *slidetypes.ThreadInfo, viewer string) unreadSnapshot {
	var latest int64
	if t.SlideMessages != nil && len(t.SlideMessages.Edges) > 0 && t.SlideMessages.Edges[0].Node != nil {
		latest = t.SlideMessages.Edges[0].Node.TimestampMS.UnixMilli()
	}
	return unreadSnapshot{base: snapshotUnread(t, viewer), latest: latest}
}

func (s *runtimeState) unreadCount(w http.ResponseWriter, r *http.Request) {
	client, _, _, _, _ := s.snapshot()
	if client == nil {
		http.Error(w, "Not signed in", 401)
		return
	}
	// Serialize scans and reuse the baseline between events. Local deltas are
	// merged at response time, including events received during the scan.
	s.countMu.Lock()
	defer s.countMu.Unlock()
	if s.countClient != client || time.Since(s.countAt) > 30*time.Second || s.countBaseline == nil {
		resp, err := client.GetMailbox(r.Context())
		if err != nil || resp == nil || resp.Mailbox == nil {
			fail(w)
			return
		}
		baseline := make(map[string]unreadSnapshot)
		viewer := strconv.FormatInt(client.GetOwnFBID(), 10)
		add := func(t *slidetypes.ThreadInfo) {
			if t != nil && t.ThreadID != "" {
				baseline[t.ThreadID] = makeUnreadSnapshot(t, viewer)
			}
		}
		for _, n := range resp.Mailbox.PinnedThreadsV2 {
			add(n.AsIGDirectThread)
		}
		page := resp.Mailbox.ThreadsByFolder
		seenCursors := make(map[string]bool)
		for {
			for _, edge := range page.Edges {
				add(edge.Node.AsIGDirectThread)
			}
			if !page.PageInfo.HasNextPage {
				break
			}
			cursor := page.PageInfo.EndCursor
			if cursor == "" || seenCursors[cursor] {
				fail(w)
				return
			}
			seenCursors[cursor] = true
			next, err := client.PaginateMailbox(r.Context(), slidetypes.MakePaginateMailboxRequest(client.GetOwnFBID(), cursor, "INBOX", nil))
			if err != nil || next == nil || next.Mailbox == nil {
				fail(w)
				return
			}
			page = next.Mailbox.ThreadsByFolder
		}
		s.countBaseline, s.countClient, s.countAt = baseline, client, time.Now()
	}
	s.mu.RLock()
	count := 0
	for id, b := range s.countBaseline {
		if s.unread[id].merge(b.base, b.latest) {
			count++
		}
	}
	for id, u := range s.unread {
		if _, known := s.countBaseline[id]; !known && u.incomingAt > u.readThrough {
			count++
		}
	}
	s.mu.RUnlock()
	httpapi.WriteJSON(w, map[string]int{"count": count})
}
