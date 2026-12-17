package events

import "sync"

type Notifier struct {
	mu      sync.Mutex
	changed chan struct{}
}

func New() *Notifier {
	return &Notifier{changed: make(chan struct{})}
}

func (notifier *Notifier) Snapshot() <-chan struct{} {
	notifier.mu.Lock()
	defer notifier.mu.Unlock()
	return notifier.changed
}

func (notifier *Notifier) Notify() {
	notifier.mu.Lock()
	close(notifier.changed)
	notifier.changed = make(chan struct{})
	notifier.mu.Unlock()
}
