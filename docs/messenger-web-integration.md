# Messenger Web integration architecture

```text
Sources/MessengerNative/
├── App/                         app and scene wiring
├── Features/                    Auth, Inbox, Chat, Search, Settings, Shell
├── Application/                 app state, orchestration, UI workflows
├── Domain/Models/                native chat/auth models
├── Domain/UseCases/              message reconciliation
├── Platform/WebKit/              WebKit host and resource loader
├── Platform/Notifications/       macOS notification integration
├── Platform/MediaCache/          authenticated native image cache
├── Integration/MessengerWeb/
│   ├── Bridge/                   typed commands/events, payload, codec
│   └── Resources/
│       ├── DOM/                  selector catalog and feature adapters
│       ├── Runtime/              scheduler, scanner, watcher, bootstrap
│       ├── Bridge/               JS transport and command facade
│       ├── message-identity.js
│       └── strip.css
├── UI/                           shared controls and design system
└── Resources/                    fonts, icons, Unicode data
```

`MessengerStore` coordinates native state and feature workflows. Views consume native models. The WebKit platform layer owns browser lifecycle and resource loading. Messenger-specific DOM knowledge belongs in `Integration/MessengerWeb`.

## DOM selector ownership

`Resources/DOM/Selectors.js` is the only source of Meta CSS selector literals. Adapters refer to named `META_SELECTORS` entries. `DomUtils.js` contains DOM-independent text/visibility helpers; feature adapters translate page structures into native payload values. `ActionDomAdapter.js`, `ComposerDomAdapter.js`, and `MessageActionDomAdapter.js` own DOM-backed actions. `Bridge/BridgeCommand.js` only exposes an adapter command facade to native code.

When Meta changes markup, update the selector entry and the feature adapter that consumes it. Do not pass selectors into the Store or SwiftUI.

## Bridge contract

`BridgeEvent.swift` enumerates the supported event names. `BridgeCommand.swift` enumerates commands exposed to native Swift. `BridgePayload` decodes each event into typed fields and carries `protocolVersion`; the JavaScript transport writes version 1 on every event. `BridgeCodec` rejects unknown events, malformed payloads, unsupported versions, and events missing their required fields, and the WebKit layer logs the rejection.

The JavaScript fragments are concatenated in the explicit order in `WebResourceLoader`. They share one closure because WebKit injects them as a single page script. Their files are grouped by adapter/runtime responsibility; the native command and event APIs are the supported cross-boundary interfaces.

## Runtime ownership

`Runtime/MutationWatcher.js` observes DOM mutations and delegates target classification to `MutationDomAdapter.js`. `Runtime/Scheduler.js` owns debounce, retry and periodic timing. `Runtime/Scanner.js` coordinates adapters, deduplicates snapshots and emits bridge events; it does not query the DOM.

Build checks verify syntax, compile-time contracts, and resource packaging. They do not prove that Meta selectors still match the live Messenger page; that requires a live WebView session.
