package zalo

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"strings"
	"time"

	"github.com/amrakk/zcago"
	"github.com/amrakk/zcago/model"
)

// Group cloud history supplements the account's short offline queue.
func (s *state) syncGroupCloud(ctx context.Context, c zcago.API, account string, wake <-chan struct{}) {
	delay := 5 * time.Second
	for ctx.Err() == nil {
		err := s.loadGroupCloud(ctx, c, account)
		s.recordCloudError(err)
		if err == nil {
			delay = 5 * time.Second
		} else {
			log.Print("Zalo group cloud sync incomplete")
		}
		wait := 5 * time.Minute
		if err != nil {
			wait = delay
			delay = min(delay*2, time.Minute)
		}
		select {
		case <-ctx.Done():
			return
		case <-wake:
		case <-time.After(wait):
		}
	}
}

func (s *state) loadGroupCloud(ctx context.Context, c zcago.API, account string) error {
	sc, err := c.GetContext()
	if err != nil {
		return err
	}
	groups, err := c.GetAllGroups(ctx)
	if err != nil || groups == nil {
		return errors.New("groups unavailable")
	}
	ids := make([]string, 0, len(groups.GridVerMap))
	for id := range groups.GridVerMap {
		id = strings.TrimPrefix(id, "g")
		if _, _, ok := parseThread("g-" + id); ok {
			ids = append(ids, id)
		}
	}
	for len(ids) > 0 {
		n := min(50, len(ids))
		batch := ids[:n]
		ids = ids[n:]
		raw, err := serviceRequest(ctx, sc, "group_cloud_message", "/api/cm/mget", map[string]any{"groupIds": batch})
		if err != nil {
			return err
		}
		var data struct {
			Messages map[string][]json.RawMessage `json:"groupMsgs"`
		}
		if json.Unmarshal(raw, &data) != nil || data.Messages == nil {
			return errors.New("invalid group cloud response")
		}
		for _, id := range batch {
			items := data.Messages[id]
			if items == nil {
				items = data.Messages["g"+id]
			}
			for _, item := range items {
				var obj map[string]json.RawMessage
				if json.Unmarshal(item, &obj) != nil || obj == nil {
					continue
				}
				obj["idTo"], _ = json.Marshal(id)
				encoded, _ := json.Marshal(obj)
				list := append(append([]byte{'['}, encoded...), ']')
				msgs, received, rejected, e := decodePreloadMessages(list)
				if e != nil {
					s.updateCounts("cloud", func(c *messageCounts) { c.Received++; c.Rejected++ })
					continue
				}
				s.updateCounts("cloud", func(c *messageCounts) {
					c.Received += int64(received)
					c.Decoded += int64(len(msgs))
					c.Rejected += int64(rejected)
				})
				for _, m := range msgs {
					inserted, e := s.saveMessage(account, model.NewGroupMessage(account, model.TGroupMessage{TMessage: m}), true, true)
					skipped := errors.Is(e, errInvalidMessage) || errors.Is(e, errInvalidThread)
					s.updateCounts("cloud", func(c *messageCounts) {
						if skipped {
							c.Rejected++
						} else if e != nil {
							c.SaveErrors++
						} else if inserted {
							c.Inserted++
						} else {
							c.Duplicates++
						}
					})
					if e != nil && !skipped {
						return errors.New("group cloud save failed")
					}
					if inserted {
						s.revision.Add(1)
					}
				}
			}
		}
	}
	return nil
}
