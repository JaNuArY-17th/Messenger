package domain

type SyncEvent struct {
	Sequence int64  `json:"sequence"`
	ThreadID string `json:"threadID"`
}

type SyncEventResponse struct {
	Cursor           int64       `json:"cursor"`
	ResetRequired    bool        `json:"resetRequired"`
	ConnectionStatus string      `json:"connectionStatus"`
	Events           []SyncEvent `json:"events"`
}
