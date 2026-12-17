package messenger

import (
	"maunium.net/go/mautrix/bridgev2"
)

func hasCredentialFields(step *bridgev2.LoginStep) bool {
	if step == nil || step.UserInputParams == nil {
		return false
	}
	hasUsername, hasPassword := false, false
	for _, field := range step.UserInputParams.Fields {
		hasUsername = hasUsername || field.ID == "username"
		hasPassword = hasPassword || field.ID == "password"
	}
	return hasUsername && hasPassword
}
