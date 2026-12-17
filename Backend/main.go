package main

import (
	"messenger-native/backend/internal/app"
	"os"
)

func main() { os.Exit(app.Run(os.Args[1:])) }
