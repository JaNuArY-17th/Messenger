import XCTest
import WebKit
@testable import MessengerNative

final class MessageDOMTests: XCTestCase {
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
}
