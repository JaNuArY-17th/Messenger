import XCTest
import WebKit
@testable import MessengerNative

final class MessageDOMTests: XCTestCase {
    @MainActor
    func testReplyResolvesOwnedActionsAfterRemountAndRejectsOtherMessages() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        let modules = ["Selectors", "DomUtils", "MessageDomAdapter", "ComposerDomAdapter", "MessageActionDomAdapter", "ActionDomAdapter"]
            .map { WebResourceLoader.loadText(named: $0, ext: "js", subdirectory: "DOM") }
            .joined(separator: "\n")
        let result = try await view.callAsyncJavaScript("""
        \(modules)
        const location = {pathname:'/t/123/'};
        const results = [];
        for (const mode of ['sibling', 'portal', 'missing']) {
          document.body.innerHTML = '<main role="main"><div role="log"><section><div role="row">' +
            '<div role="article" data-message-id="target">hello</div></div></section>' +
            '<div role="row"><div role="article" data-message-id="other"></div>' +
            '<button aria-label="Reply" id="wrong"></button></div></div><span id="label">Reply</span></main>';
          const main = document.querySelector('main');
          const row = document.querySelector('[role=row]');
          let wrong = false;
          document.getElementById('wrong').onclick = () => wrong = true;
          let count = 0;
          row.onpointerover = event => {
            if (event.pointerType !== 'mouse' || mode === 'missing') return;
            if (++count === 1) {
              row.firstElementChild.replaceWith(row.firstElementChild.cloneNode(true));
              return;
            }
            if (document.getElementById('actions')) return;
            const bar = document.createElement('div');
            bar.id = 'actions';
            bar.setAttribute('role','toolbar');
            bar.innerHTML = '<button aria-labelledby="label"></button>';
            if (mode === 'portal') row.setAttribute('aria-owns', 'actions');
            (mode === 'portal' ? document.body : row.parentElement).append(bar);
            bar.firstChild.onclick = () => main.insertAdjacentHTML('beforeend','<button aria-label="Cancel reply">X</button>');
          };
          const response = await ACTION_DOM_ADAPTER.replyToMessage('target','123',mode);
          results.push(response.status, wrong);
          ACTION_DOM_ADAPTER.cancelReply(mode);
        }
        return results.join(':');
        """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(result as? String, "prepared:false:prepared:false:replyActionNotFound:false")
    }

    @MainActor
    func testReplyPreparationUsesScraperViewportForStableAndFallbackIDs() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        let modules = ["Selectors", "DomUtils", "MessageDomAdapter", "ComposerDomAdapter", "MessageActionDomAdapter", "ActionDomAdapter"]
            .map { WebResourceLoader.loadText(named: $0, ext: "js", subdirectory: "DOM") }
            .joined(separator: "\n")

        let result = try await view.callAsyncJavaScript("""
        \(modules)
        const location = {pathname: '/t/123/'};
        const results = [];
        for (const stable of [true, false]) {
          document.body.innerHTML = '<div role="main"><div role="grid"><div role="row"><div role="article" ' +
            (stable ? 'data-message-id="m1" ' : '') + 'style="height:100px"><div data-scope="messages_table" ' +
            (stable ? 'data-message-id="m1" ' : '') + '><div dir="auto">H bí đỏ</div>' +
            '<button role="button" aria-label="Reply"></button></div></div></div></div>';
          const target = scrapeMessages(true)?.[0];
          if (!target) return 'scrape-failed';
          const replyAction = document.querySelector('[aria-label="Reply"]');
          replyAction.addEventListener('click', () => {
            const banner = document.createElement('button');
            banner.setAttribute('aria-label', 'Cancel reply');
            banner.style.cssText = 'width:24px;height:24px';
            banner.addEventListener('click', () => banner.remove());
            document.querySelector('[role="main"]').appendChild(banner);
          });

          const response = await ACTION_DOM_ADAPTER.replyToMessage(target.id, '123', stable ? 'request-stable' : 'request-fallback');
          const matchesBeforeRerender = replyMatches('123', target.id, response.requestID);
          const oldButton = replyBannerButton();
          const replacement = oldButton.cloneNode(true);
          replacement.style.cssText = 'width:24px;height:24px';
          replacement.addEventListener('click', () => replacement.remove());
          oldButton.replaceWith(replacement);
          const matchesAfterRerender = replyMatches('123', target.id, response.requestID);
          ACTION_DOM_ADAPTER.cancelReply('stale-request');
          const staleCancelPreserved = !!replyBannerButton();
          ACTION_DOM_ADAPTER.cancelReply(response.requestID);
          results.push([response.status, matchesBeforeRerender, matchesAfterRerender, staleCancelPreserved, !replyBannerButton()].join(':'));
        }
        return results.join('|');
        """, arguments: [:], in: nil, contentWorld: .page)

        XCTAssertEqual(result as? String, "prepared:true:true:true:true|prepared:true:true:true:true")
    }

    @MainActor
    func testReplyPreparationMountsToolbarOnHoverAndConfirmsBanner() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        let modules = ["Selectors", "DomUtils", "MessageDomAdapter", "ComposerDomAdapter", "MessageActionDomAdapter", "ActionDomAdapter"]
            .map { WebResourceLoader.loadText(named: $0, ext: "js", subdirectory: "DOM") }
            .joined(separator: "\n")

        let result = try await view.callAsyncJavaScript("""
        \(modules)
        const location = {pathname: '/t/456/'};
        document.body.innerHTML =
          '<div role="main">' +
            '<button aria-label="Close" style="width:24px;height:24px"></button>' +
            '<div role="grid"><div role="row"><div role="gridcell">' +
              '<div role="article" data-message-id="m-hover" style="height:80px">' +
                '<div data-scope="messages_table" data-message-id="m-hover"><div dir="auto">Gôn</div></div>' +
              '</div>' +
            '</div></div></div>' +
          '</div>';

        const row = document.querySelector('[role="row"]');
        let hoveredCount = 0;
        row.addEventListener('mouseover', () => {
          hoveredCount++;
          if (row.querySelector('[role="toolbar"]')) return;
          const toolbar = document.createElement('div');
          toolbar.setAttribute('role', 'toolbar');
          const replyBtn = document.createElement('div');
          replyBtn.setAttribute('role', 'button');
          replyBtn.innerHTML = '<svg aria-label="Trả lời"></svg>';
          replyBtn.addEventListener('click', () => {
            const banner = document.createElement('div');
            banner.innerHTML = '<span>Đang trả lời Gôn</span><button aria-label="Đóng" style="width:24px;height:24px"></button>';
            banner.querySelector('button').addEventListener('click', () => banner.remove());
            document.querySelector('[role="main"]').appendChild(banner);
          });
          toolbar.appendChild(replyBtn);
          row.appendChild(toolbar);
        });

        const decoyMatchedBefore = !!replyBannerButton();
        const response = await ACTION_DOM_ADAPTER.replyToMessage('m-hover', '456', 'req-hover');
        const matchedBanner = replyMatches('456', 'm-hover', 'req-hover');
        ACTION_DOM_ADAPTER.cancelReply('req-hover');
        const clearedAfterCancel = !replyBannerButton();
        return [decoyMatchedBefore, hoveredCount > 0, response.status, matchedBanner, clearedAfterCancel].join(':');
        """, arguments: [:], in: nil, contentWorld: .page)

        XCTAssertEqual(result as? String, "false:true:prepared:true:true")
    }

    @MainActor
    func testMediaAndHistoryInWebKit() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        let modules = ["Selectors", "DomUtils", "MessageDomAdapter", "ActionDomAdapter"]
            .map { WebResourceLoader.loadText(named: $0, ext: "js", subdirectory: "DOM") }
            .joined(separator: "\n")
        let identity = WebResourceLoader.loadText(named: "message-identity", ext: "js")
        for reverse in [false, true] {
            let result = try await view.callAsyncJavaScript("""
            \(identity)
            \(modules)
            const location = {pathname: reverse ? '/t/22/' : '/e2ee/t/11/'};
            const scheduleFastLogScan = () => {};
            document.body.innerHTML = '<div role="main"><div style="height:180px;overflow:auto;display:flex;flex-direction:' +
                (reverse ? 'column-reverse' : 'column') + '"><div role="log" style="flex:none"></div></div></div>';
            const log = document.querySelector('[role=log]');
            function add(n) {
              log.insertAdjacentHTML('afterbegin', '<div role="article" data-message-id="m'+n+'" style="height:120px"><button><img src="data:," width="80" height="80"></button></div>');
            }
            [5,4,3].forEach(add);
            const owner = log.parentElement;
            owner.scrollTop = reverse ? 0 : 180;
            const ids = [];
            for (let i=2; i>=0; i--) {
              setTimeout(() => add(i), 350);
              const page = await ACTION_DOM_ADAPTER.loadOlderMessages(String(i), reverse ? '22' : '11', 'm'+(i+1));
              if (page.status !== 'loaded') return page.status;
              const rows = JSON.parse(page.messagesJSON);
              ids.push(rows[0].id + rows[0].attachments[0].kind);
            }
            return ids.join(',');
            """, arguments: ["reverse": reverse], in: nil, contentWorld: .page)
            XCTAssertEqual(result as? String, "m2image,m1image,m0image")
        }
    }

    @MainActor
    func testSendTextInUnfocusedOffscreenWebKit() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 920, height: 720))
        webView.alphaValue = 0.001
        container.addSubview(webView)
        container.addSubview(textView)
        window.contentView = container
        window.makeFirstResponder(textView)

        let modules = ["Selectors", "DomUtils", "MessageDomAdapter", "ComposerDomAdapter", "MessageActionDomAdapter", "ActionDomAdapter"]
            .map { WebResourceLoader.loadText(named: $0, ext: "js", subdirectory: "DOM") }
            .joined(separator: "\n")

        let result = try await webView.callAsyncJavaScript("""
        \(modules)
        const location = {pathname: '/t/789/'};
        const scanMessagesOnly = () => {};
        document.body.innerHTML =
          '<div role="main">' +
            '<div role="region">' +
              '<div role="textbox" contenteditable="true" data-lexical-editor="true"><p><br></p></div>' +
            '</div>' +
            '<div id="send-slot"></div>' +
          '</div>';
        const box = document.querySelector('[role="textbox"]');
        let sentText = null;
        box.addEventListener('input', () => {
          setTimeout(() => {
            const slot = document.getElementById('send-slot');
            if (slot.querySelector('button')) return;
            const btn = document.createElement('button');
            btn.setAttribute('aria-label', 'Nhấn Enter để gửi');
            btn.addEventListener('click', () => {
              sentText = box.textContent.trim();
              box.innerHTML = '<p><br></p>';
              btn.remove();
            });
            slot.appendChild(btn);
          }, 70);
        });

        const ok = await ACTION_DOM_ADAPTER.sendText('Xin chào WebKit', '789', '', 'req-send-1', '');
        return JSON.stringify({ ok, sentText, remaining: box.textContent.trim() });
        """, arguments: [:], in: nil, contentWorld: .page)

        XCTAssertEqual(result as? String, #"{"ok":true,"sentText":"Xin chào WebKit","remaining":""}"#)
    }

    @MainActor
    func testSendTextFallsBackToEnterKeyWhenNoSendButton() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        let modules = ["Selectors", "DomUtils", "MessageDomAdapter", "ComposerDomAdapter", "MessageActionDomAdapter", "ActionDomAdapter"]
            .map { WebResourceLoader.loadText(named: $0, ext: "js", subdirectory: "DOM") }
            .joined(separator: "\n")

        let result = try await view.callAsyncJavaScript("""
        \(modules)
        const location = {pathname: '/e2ee/t/999/'};
        const scanMessagesOnly = () => {};
        document.body.innerHTML =
          '<div role="main">' +
            '<div role="textbox" contenteditable="true" data-lexical-editor="true"><p><br></p></div>' +
          '</div>';
        const box = document.querySelector('[role="textbox"]');
        let sentViaEnter = null;
        box.addEventListener('keydown', (e) => {
          if (e.key === 'Enter' && !e.shiftKey) {
            sentViaEnter = box.textContent.trim();
            box.innerHTML = '<p><br></p>';
          }
        });

        const ok = await ACTION_DOM_ADAPTER.sendText('Hello Enter', '999', '', 'req-send-2', '');
        return JSON.stringify({ ok, sentViaEnter });
        """, arguments: [:], in: nil, contentWorld: .page)

        XCTAssertEqual(result as? String, #"{"ok":true,"sentViaEnter":"Hello Enter"}"#)
    }

    @MainActor
    func testCompilerBrokerOpenThreadWaitsForHydrationAndCancelsStaleRequest() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        let domModules = ["Selectors", "DomUtils", "MessageDomAdapter", "ComposerDomAdapter", "MessageActionDomAdapter", "ActionDomAdapter"]
            .map { WebResourceLoader.loadText(named: $0, ext: "js", subdirectory: "DOM") }
            .joined(separator: "\n")
        let networkHook = WebResourceLoader.loadText(named: "NetworkHook", ext: "js", subdirectory: "Runtime")
        let compilerBroker = WebResourceLoader.loadText(named: "CompilerBroker", ext: "js", subdirectory: "Runtime")

        let result = try await view.callAsyncJavaScript("""
        const location = {pathname: '/t/100/'};
        const post = () => {};
        const scanMessagesOnly = () => {};
        const scanNow = () => {};
        \(networkHook)
        \(domModules)
        \(compilerBroker)
        ACTION_DOM_ADAPTER.selectThread = (href) => {
          location.pathname = href;
          setTimeout(() => {
            document.body.innerHTML =
              '<div role="main">' +
                '<div role="log">' +
                  '<div role="row"><div role="article" data-message-id="m200"><div data-scope="messages_table" data-message-id="m200"><div dir="auto">Hydrated 200</div></div></div></div>' +
                '</div>' +
                '<div role="textbox" contenteditable="true" data-lexical-editor="true"></div>' +
              '</div>';
          }, 60);
          return true;
        };

        const firstPromise = COMPILER_BROKER.openThread('100', '/t/100/', 'req-1', 2000);
        const secondPromise = COMPILER_BROKER.openThread('200', '/t/200/', 'req-2', 2000);
        const [first, second] = await Promise.all([firstPromise, secondPromise]);
        return JSON.stringify({
          firstStatus: first.status,
          secondStatus: second.status,
          secondCount: second.messages.length,
          secondText: second.messages[0]?.text || ''
        });
        """, arguments: [:], in: nil, contentWorld: .page)

        XCTAssertEqual(result as? String, #"{"firstStatus":"cancelled","secondStatus":"ok","secondCount":1,"secondText":"Hydrated 200"}"#)
    }

    @MainActor
    func testCompilerBrokerSendMessageWaitsForRouteAndComposerReady() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        let domModules = ["Selectors", "DomUtils", "MessageDomAdapter", "ComposerDomAdapter", "MessageActionDomAdapter", "ActionDomAdapter"]
            .map { WebResourceLoader.loadText(named: $0, ext: "js", subdirectory: "DOM") }
            .joined(separator: "\n")
        let networkHook = WebResourceLoader.loadText(named: "NetworkHook", ext: "js", subdirectory: "Runtime")
        let compilerBroker = WebResourceLoader.loadText(named: "CompilerBroker", ext: "js", subdirectory: "Runtime")

        let result = try await view.callAsyncJavaScript("""
        const location = {pathname: '/'};
        const post = () => {};
        const scanMessagesOnly = () => {};
        const scanNow = () => {};
        \(networkHook)
        \(domModules)
        \(compilerBroker)
        let sentText = null;
        ACTION_DOM_ADAPTER.selectThread = (href) => {
          setTimeout(() => {
            location.pathname = href;
            document.body.innerHTML =
              '<div role="main">' +
                '<div role="textbox" contenteditable="true" data-lexical-editor="true"><p><br></p></div>' +
                '<button aria-label="Send" id="send-btn" style="display:none"></button>' +
              '</div>';
            const box = document.querySelector('[role="textbox"]');
            const btn = document.getElementById('send-btn');
            box.addEventListener('input', () => { btn.style.display = 'block'; });
            btn.addEventListener('click', () => {
              sentText = box.textContent.trim();
              box.innerHTML = '<p><br></p>';
            });
          }, 80);
          return true;
        };

        const res = await COMPILER_BROKER.sendMessage('First try', '555', '', 'req-first', '');
        return JSON.stringify({ status: res.status, reason: res.reason, sentText });
        """, arguments: [:], in: nil, contentWorld: .page)

        XCTAssertEqual(result as? String, #"{"status":"sent","reason":"ok","sentText":"First try"}"#)
    }

    @MainActor
    func testComposerSelfHealsViaPasteWhenLexicalIgnoresExecCommand() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        let domModules = ["Selectors", "DomUtils", "MessageDomAdapter", "ComposerDomAdapter", "MessageActionDomAdapter", "ActionDomAdapter"]
            .map { WebResourceLoader.loadText(named: $0, ext: "js", subdirectory: "DOM") }
            .joined(separator: "\n")
        let networkHook = WebResourceLoader.loadText(named: "NetworkHook", ext: "js", subdirectory: "Runtime")
        let compilerBroker = WebResourceLoader.loadText(named: "CompilerBroker", ext: "js", subdirectory: "Runtime")

        let result = try await view.callAsyncJavaScript("""
        const location = {pathname: '/t/777/'};
        const post = () => {};
        const scanMessagesOnly = () => {};
        const scanNow = () => {};
        \(networkHook)
        \(domModules)
        \(compilerBroker)
        document.body.innerHTML =
          '<div role="main">' +
            '<div role="textbox" contenteditable="true" data-lexical-editor="true"><p><br></p></div>' +
            '<div id="slot"></div>' +
          '</div>';
        const box = document.querySelector('[role="textbox"]');
        let pastedText = null;
        let sentText = null;
        // Simulate Lexical ignoring execCommand('insertText') (no send button mounts),
        // but accepting ClipboardEvent('paste') and mounting the Send button.
        box.addEventListener('paste', (e) => {
          e.preventDefault();
          pastedText = e.clipboardData.getData('text/plain');
          box.innerHTML = '<p>' + pastedText + '</p>';
          const slot = document.getElementById('slot');
          slot.innerHTML = '<button aria-label="Nhấn Enter để gửi"></button>';
          slot.querySelector('button').addEventListener('click', () => {
            sentText = box.textContent.trim();
            box.innerHTML = '<p><br></p>';
          });
        });

        const res = await COMPILER_BROKER.sendMessage('Recovered text', '777', '', 'req-heal', '');
        return JSON.stringify({
          status: res.status,
          recovered: res.details.recovered,
          sendBtnFound: res.details.sendBtnFound,
          pastedText,
          sentText
        });
        """, arguments: [:], in: nil, contentWorld: .page)

        XCTAssertEqual(result as? String, #"{"status":"sent","recovered":true,"sendBtnFound":true,"pastedText":"Recovered text","sentText":"Recovered text"}"#)
    }

    @MainActor
    func testComposerHandlesAsyncLexicalBeforeInputFlush() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        let domModules = ["Selectors", "DomUtils", "MessageDomAdapter", "ComposerDomAdapter", "MessageActionDomAdapter", "ActionDomAdapter"]
            .map { WebResourceLoader.loadText(named: $0, ext: "js", subdirectory: "DOM") }
            .joined(separator: "\n")
        let networkHook = WebResourceLoader.loadText(named: "NetworkHook", ext: "js", subdirectory: "Runtime")
        let compilerBroker = WebResourceLoader.loadText(named: "CompilerBroker", ext: "js", subdirectory: "Runtime")

        let result = try await view.callAsyncJavaScript("""
        const location = {pathname: '/e2ee/t/7015886435199386/'};
        const post = () => {};
        const scanMessagesOnly = () => {};
        const scanNow = () => {};
        \(networkHook)
        \(domModules)
        \(compilerBroker)
        document.body.innerHTML =
          '<div role="main">' +
            '<div role="textbox" contenteditable="true" data-lexical-editor="true"><p><br></p></div>' +
            '<div id="slot"></div>' +
          '</div>';
        const box = document.querySelector('[role="textbox"]');
        let sentText = null;
        // Simulate Lexical calling preventDefault() on beforeinput and flushing DOM asynchronously
        box.addEventListener('beforeinput', (e) => {
          if (e.inputType === 'insertText' && e.data) {
            e.preventDefault();
            const text = e.data;
            setTimeout(() => {
              box.innerHTML = '<p>' + text + '</p>';
              const slot = document.getElementById('slot');
              slot.innerHTML = '<button aria-label="Nhấn Enter để gửi"></button>';
              slot.querySelector('button').addEventListener('click', () => {
                sentText = box.textContent.trim();
                box.innerHTML = '<p><br></p>';
              });
            }, 40);
          }
        });

        const res = await COMPILER_BROKER.sendMessage('Async Lexical', '7015886435199386', '', 'req-async-lex', '');
        return JSON.stringify({ status: res.status, reason: res.reason, sentText });
        """, arguments: [:], in: nil, contentWorld: .page)

        XCTAssertEqual(result as? String, #"{"status":"sent","reason":"ok","sentText":"Async Lexical"}"#)
    }
}
