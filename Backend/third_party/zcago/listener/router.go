package listener

import (
	"context"
	"encoding/json"
	"fmt"
	"strconv"
	"sync"
	"time"

	"github.com/amrakk/zcago/errs"
	"github.com/amrakk/zcago/internal/logger"
	"github.com/amrakk/zcago/listener/events"
	"github.com/amrakk/zcago/model"
)

func (ln *listener) router(ctx context.Context, version, cmd, sub uint, body BaseWSMessage) {
	key := fmt.Sprintf("%d_%d_%d", version, cmd, sub)

	switch key {
	case "1_1_1":
		ln.handleCipherKey(ctx, body)

	case "1_501_0":
		ln.handleMessages(ctx, body)

	case "1_502_0":
		ln.handleMessagesStatus(ctx, body)

	case "1_510_0", "1_510_1":
		ln.handleOldMessages(ctx, body, model.ThreadTypeUser)
	case "1_511_0", "1_511_1":
		ln.handleOldMessages(ctx, body, model.ThreadTypeGroup)

	case "1_521_0":
		ln.handleGroupMessages(ctx, body)

	case "1_522_0":
		ln.handleGroupMessagesStatus(ctx, body)

	case "1_601_0":
		ln.handleControls(ctx, body)

	case "1_602_0":
		ln.handleControls(ctx, body)
		ln.handleActions(ctx, body)

	case "1_603_0", "1_604_0":
		ln.handleControls(ctx, body)

	case "1_610_1":
		ln.handleOldReactions(ctx, body, model.ThreadTypeUser)

	case "1_611_1":
		ln.handleOldReactions(ctx, body, model.ThreadTypeGroup)

	case "1_612_0":
		ln.handleReactions(ctx, body)

	case "1_3000_0":
		ln.handleDuplicateConnection()

	default:
	}
}

func (ln *listener) handleCipherKey(ctx context.Context, body BaseWSMessage) {
	if body.Key == nil {
		return
	}
	key := *body.Key
	if key == "" {
		return
	}

	ln.mu.Lock()
	ln.cipherKey = key
	if ln.pingStopper != nil {
		(*ln.pingStopper)()
		ln.pingStopper = nil
	}
	ln.mu.Unlock()

	emit(ctx, ln.ch.CipherKey, key)

	ping := func() {
		payload := WSPayload{
			Version: 1,
			CMD:     2,
			SubCMD:  1,
			Data:    map[string]any{"eventId": time.Now().UnixMilli()},
		}
		if err := ln.SendWS(ctx, payload, false); err != nil {
			ln.emitError(ctx, errs.WrapZCA("failed to send ping:", "ping", err))
		}
	}

	interval := ln.sc.WSPingInterval()
	if interval <= 0 {
		interval = 25 * time.Second
	}
	interval = min(max(interval, 10*time.Second), 25*time.Second)

	stop := startPingLoop(ctx, interval, ping)
	ln.mu.Lock()
	if ctx.Err() != nil {
		ln.mu.Unlock()
		stop()
		return
	}
	if ln.pingStopper != nil {
		(*ln.pingStopper)()
	}
	ln.pingStopper = &stop
	ln.mu.Unlock()
}

func (ln *listener) handleMessages(ctx context.Context, body BaseWSMessage) {
	eventData, err := decodeEventData[events.MessageEventData](body, ln.getCipherKey())
	if err != nil {
		err = errs.WrapZCA("Failed to decode event data:", "listener.handleMessages", err)
		ln.emitError(ctx, err)
		return
	}

	uid := ln.sc.UID()
	for _, msg := range eventData.Data.Msgs {
		if msg.Undo != nil {
			undo := model.NewUndo(uid, *msg.Undo, false)
			if undo.IsSelf && !ln.selfListen {
				continue
			}
			emit(ctx, ln.ch.Undo, undo)
		} else if msg.Message != nil {
			message := model.NewUserMessage(uid, *msg.Message)
			if message.IsSelf() && !ln.selfListen {
				continue
			}
			emit(ctx, ln.ch.Message, model.Message(message))
		}
	}
}

func (ln *listener) handleOldMessages(ctx context.Context, body BaseWSMessage, threadType model.ThreadType) {
	eventData, err := decodeEventData[events.OldMessagesEventData](body, ln.getCipherKey())
	if err != nil {
		ln.emitError(ctx, errs.WrapZCA("Failed to decode event data:", "listener.handleOldMessages", err))
		return
	}
	batch := decodeOldMessages(eventData.Data, ln.sc.UID(), threadType)
	emit(ctx, ln.ch.OldMessages, batch)
}

func decodeOldMessages(data events.OldMessagesEventData, uid string, threadType model.ThreadType) model.OldMessages {
	items := data.Msgs
	if threadType == model.ThreadTypeGroup {
		items = data.GroupMsgs
	} else {
		items = append(items, data.PageMsgs...)
	}
	batch := model.NewOldMessage(make([]model.Message, 0, len(items)), threadType)
	for _, raw := range items {
		if threadType == model.ThreadTypeGroup {
			var gm model.TGroupMessage
			if json.Unmarshal(raw, &gm) != nil || gm.MsgID == "" {
				batch.Invalid = true
				continue
			}
			batch.Messages = append(batch.Messages, model.NewGroupMessage(uid, gm))
		} else {
			var m model.TMessage
			if json.Unmarshal(raw, &m) != nil || m.MsgID == "" {
				batch.Invalid = true
				continue
			}
			batch.Messages = append(batch.Messages, model.NewUserMessage(uid, m))
		}
	}
	moreRaw := data.More
	if len(moreRaw) == 0 {
		moreRaw = data.HasMore
	}
	var more bool
	switch string(moreRaw) {
	case "1", "true", `"1"`:
		more = true
		batch.More = &more
	case "0", "false", `"0"`:
		batch.More = &more
	}
	if json.Unmarshal(data.LastActionID, &batch.Cursor) != nil && len(data.LastActionID) > 0 && data.LastActionID[0] >= '0' && data.LastActionID[0] <= '9' {
		batch.Cursor = string(data.LastActionID)
	}
	return batch
}

func (ln *listener) handleMessagesStatus(ctx context.Context, body BaseWSMessage) {
	eventData, err := decodeEventData[events.MessageStatusEventData](body, ln.getCipherKey())
	if err != nil {
		err = errs.WrapZCA("Failed to decode event data:", "listener.handleMessagesStatus", err)
		ln.emitError(ctx, err)
		return
	}

	// Always triggered by others; no self-check needed
	if len(eventData.Data.DeliveredMessages) > 0 {
		deliveredMsgs := make([]model.DeliveredMessage, 0, len(eventData.Data.DeliveredMessages))
		for _, dm := range eventData.Data.DeliveredMessages {
			deliveredMsgs = append(deliveredMsgs, model.NewUserDeliveredMessage(dm))
		}
		emit(ctx, ln.ch.DeliveredMessages, deliveredMsgs)
	}
	if len(eventData.Data.SeenMessages) > 0 {
		seenMsgs := make([]model.SeenMessage, 0, len(eventData.Data.SeenMessages))
		for _, sm := range eventData.Data.SeenMessages {
			seenMsgs = append(seenMsgs, model.NewUserSeenMessage(sm))
		}
		emit(ctx, ln.ch.SeenMessages, seenMsgs)
	}
}

func (ln *listener) handleGroupMessages(ctx context.Context, body BaseWSMessage) {
	eventData, err := decodeEventData[events.GroupMessageEventData](body, ln.getCipherKey())
	if err != nil {
		err = errs.WrapZCA("Failed to decode event data:", "listener.handleGroupMessages", err)
		ln.emitError(ctx, err)
		return
	}

	for _, msg := range eventData.Data.GroupMsgs {
		if msg.Undo != nil {
			undo := model.NewUndo(ln.sc.UID(), *msg.Undo, true)
			if undo.IsSelf && !ln.selfListen {
				continue
			}
			emit(ctx, ln.ch.Undo, undo)
		} else if msg.Message != nil {
			message := model.NewGroupMessage(ln.sc.UID(), *msg.Message)
			if message.IsSelf() && !ln.selfListen {
				continue
			}
			emit(ctx, ln.ch.Message, model.Message(message))
		}
	}
}

func (ln *listener) handleGroupMessagesStatus(ctx context.Context, body BaseWSMessage) {
	eventData, err := decodeEventData[events.GroupMessageStatusEventData](body, ln.getCipherKey())
	if err != nil {
		err = errs.WrapZCA("Failed to decode event data:", "listener.handleGroupMessagesStatus", err)
		ln.emitError(ctx, err)
		return
	}

	uid := ln.sc.UID()
	if len(eventData.Data.DeliveredMessages) > 0 {
		deliveredMsgs := make([]model.DeliveredMessage, 0, len(eventData.Data.DeliveredMessages))
		for _, dm := range eventData.Data.DeliveredMessages {
			deliveredObject := model.NewGroupDeliveredMessage(uid, dm)
			if deliveredObject.IsSelf() && !ln.selfListen {
				continue
			}
			deliveredMsgs = append(deliveredMsgs, deliveredObject)
		}
		emit(ctx, ln.ch.DeliveredMessages, deliveredMsgs)
	}
	if len(eventData.Data.SeenMessages) > 0 {
		seenMsgs := make([]model.SeenMessage, 0, len(eventData.Data.SeenMessages))
		for _, sm := range eventData.Data.SeenMessages {
			seenObject := model.NewGroupSeenMessage(uid, sm)
			if seenObject.IsSelf() && !ln.selfListen {
				continue
			}
			seenMsgs = append(seenMsgs, seenObject)
		}
		emit(ctx, ln.ch.SeenMessages, seenMsgs)
	}
}

func (ln *listener) handleReactions(ctx context.Context, body BaseWSMessage) {
	eventData, err := decodeEventData[events.ReactionEventData](body, ln.getCipherKey())
	if err != nil {
		err = errs.WrapZCA("Failed to decode event data:", "listener.handleReaction", err)
		ln.emitError(ctx, err)
		return
	}

	uid := ln.sc.UID()
	for _, r := range eventData.Data.Reactions {
		reaction := model.NewReaction(uid, r, model.ThreadTypeUser)
		if reaction.IsSelf && !ln.selfListen {
			continue
		}
		emit(ctx, ln.ch.Reaction, reaction)
	}
	for _, r := range eventData.Data.GroupReactions {
		reaction := model.NewReaction(uid, r, model.ThreadTypeGroup)
		if reaction.IsSelf && !ln.selfListen {
			continue
		}
		emit(ctx, ln.ch.Reaction, reaction)
	}
}

func (ln *listener) handleOldReactions(ctx context.Context, body BaseWSMessage, threadType model.ThreadType) {
	eventData, err := decodeEventData[events.ReactionEventData](body, ln.getCipherKey())
	if err != nil {
		err = errs.WrapZCA("Failed to decode event data", "listener.handleOldReactions", err)
		ln.emitError(ctx, err)
		return
	}

	reactions := make([]model.Reaction, 0, len(eventData.Data.Reactions)+len(eventData.Data.GroupReactions))

	selected := eventData.Data.Reactions
	if threadType == model.ThreadTypeGroup {
		selected = eventData.Data.GroupReactions
	}

	uid := ln.sc.UID()
	for _, r := range selected {
		reactionObject := model.NewReaction(uid, r, threadType)
		reactions = append(reactions, reactionObject)
	}

	emit(ctx, ln.ch.OldReactions, model.NewOldReactions(reactions, threadType))
}

func (ln *listener) handleActions(ctx context.Context, body BaseWSMessage) {
	eventData, err := decodeEventData[events.ActionEventData](body, ln.getCipherKey())
	if err != nil {
		err = errs.WrapZCA("Failed to decode event data:", "listener.handleActions", err)
		ln.emitError(ctx, err)
		return
	}

	for _, action := range eventData.Data.Actions {
		switch action.ActionType {
		case "typing":
			// Always triggered by others; no self-check needed			switch action.Action {
			switch action.Action {
			case "typing":
				typingObject := model.NewUserTyping(action.Data.Typing)
				emit(ctx, ln.ch.Typing, model.Typing(typingObject))
			case "gtyping":
				typingObject := model.NewGroupTyping(action.Data.GroupTyping)
				emit(ctx, ln.ch.Typing, model.Typing(typingObject))
			}
		default:
			continue
		}
	}
}

func (ln *listener) handleControls(ctx context.Context, body BaseWSMessage) {
	eventData, err := decodeEventData[events.ControlEventData](body, ln.getCipherKey())
	if err != nil {
		err = errs.WrapZCA("Failed to decode event data:", "listener.handleControls", err)
		ln.emitError(ctx, err)
		return
	}

	for _, ctrl := range eventData.Data.Controls {
		content := ctrl.Content

		switch content.ActionType {
		case "syncmsgmb", "transfer_msg", "transfer_sync2", "sync_v2":
			if len(content.RawData) > 0 {
				select {
				case ln.ch.SyncEvent <- SyncEvent{Action: content.Action, Data: content.RawData}:
				case <-ctx.Done():
				default:
					ln.emitError(ctx, fmt.Errorf("sync event queue full"))
				}
			}
		case "voip":
			if len(content.RawData) > 0 {
				select {
				case ln.ch.VoIPEvent <- VoIPEvent{Action: content.Action, Data: content.RawData}:
				case <-ctx.Done():
				default:
					ln.emitError(ctx, fmt.Errorf("voip event queue full"))
				}
			}
		case "file_done":
			ln.handleFileDone(ctx, content)
		case "group":
			ln.handleGroupEvent(ctx, content)
		case "fr":
			ln.handleFriendEvent(ctx, content)
		}
	}
}

func (ln *listener) handleFileDone(ctx context.Context, content events.ControlContent) {
	if content.FileID == nil || content.Data.UploadAttachment == nil {
		return
	}

	idStr := strconv.FormatInt(*content.FileID, 10)
	url := content.Data.UploadAttachment.URL
	uploadObject := model.NewUploadAttachment(idStr, url)

	ln.sc.UploadCallback().Deliver(uploadObject)
	emit(ctx, ln.ch.UploadAttachment, uploadObject)
}

func (ln *listener) handleGroupEvent(ctx context.Context, content events.ControlContent) {
	if content.Data.GroupEvent == nil {
		return
	}

	// 31/08/2024
	// For some reason, Zalo send both join and join_reject event when admin approve join requests
	// Zalo itself doesn't seem to handle this properly either, so we gonna ignore the join_reject event
	if content.Action == "join_reject" {
		return
	}

	ev := model.NewGroupEvent(ln.sc.UID(), content.Action, content.Data.GroupEvent)
	if ev.IsSelf() && !ln.selfListen {
		return
	}
	emit(ctx, ln.ch.Group, ev)
}

func (ln *listener) handleFriendEvent(ctx context.Context, content events.ControlContent) {
	if content.Data.FriendEvent == nil {
		return
	}

	// 31/08/2024
	// For some reason, Zalo send both join and join_reject event when admin approve join requests
	// Zalo itself doesn't seem to handle this properly either, so we gonna ignore the join_reject event
	if content.Action == "req" {
		return
	}

	ev := model.NewFriendEvent(ln.sc.UID(), content.Action, content.Data.FriendEvent)
	if ev.IsSelf() && !ln.selfListen {
		return
	}
	emit(ctx, ln.ch.Friend, ev)
}

func (ln *listener) handleDuplicateConnection() {
	logger.Log(ln.sc).Error()
	logger.Log(ln.sc).Error("Another connection is opened, closing this one")
	logger.Log(ln.sc).Error()

	client := ln.getClient()
	if client != nil {
		client.Close(ZaloDuplicateConnection, "Another connection is opened, closing this one")
	}
}

//
// Helpers
//

func startPingLoop(ctx context.Context, interval time.Duration, f func()) func() {
	ticker := time.NewTicker(interval)
	done := make(chan struct{})

	go func() {
		defer ticker.Stop()
		f()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				f()
			case <-done:
				return
			}
		}
	}()

	var once sync.Once
	return func() { once.Do(func() { close(done) }) }
}
