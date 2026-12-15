import AppKit
import OpenHootContracts
import WebKit

/// Native callbacks live in an isolated JS world, never in the generated page's global scope.
@MainActor
public final class HTMLPageRenderer: NSObject, WKScriptMessageHandler, WKNavigationDelegate,
    WKUIDelegate
{
    public let webView: WKWebView
    public private(set) var revision = UUID()
    public private(set) var isReady = false
    public private(set) var contentHeight: Double = 0
    public var onContentHeight: ((UUID, Double) -> Void)?
    public var onReady: ((UUID, [String]) -> Void)?
    public var onFirstContent: ((UUID) -> Void)?
    /// First nonempty transport chunk, even if it is still an unfinished style/tag.
    public var onStreamStarted: ((UUID) -> Void)?
    public var onUserScroll: (() -> Void)?
    public var onNormalizedHTML: ((UUID, String) -> Void)?
    public var onFollowup: ((String) -> Void)?
    public var onFailure: ((UUID, String) -> Void)?
    public var onWarning: ((String) -> Void)?
    public var onOpenURL: ((URL) -> Void)?
    private static let world = WKContentWorld.world(name: "GenerativeUIHost")
    private var allowInitialNavigation = false
    private var streamHostReady = false
    private var streamEnded = false
    private var receivedStreamContent = false
    private var pendingHTML = ""
    private var streamPump: Task<Void, Never>?
    private var expectedURL: URL?
    private var streaming = false
    private var navigation: WKNavigation?
    private var snapshot: [String: Any] = [
        "completed": 0, "progress": 0.0, "playing": true, "follow": false,
    ]
    private var loadTimeout: Task<Void, Never>?

    public override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.suppressesIncrementalRendering = false
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(
            WeakHandler(self), contentWorld: Self.world, name: "canvas")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.isInspectable = true
        webView.setValue(false, forKey: "drawsBackground")
    }

    public func load(_ document: HTMLDocument, revision: UUID) throws {
        try document.validate()
        loadTimeout?.cancel()
        self.revision = revision
        isReady = false
        allowInitialNavigation = true
        contentHeight = 0
        onContentHeight?(revision, 0)
        streamPump?.cancel()
        pendingHTML = ""
        expectedURL = nil
        streaming = false
        streamHostReady = false
        snapshot = ["completed": 0, "progress": 0.0, "playing": true, "follow": false]
        webView.isHidden = true
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(
            WKUserScript(
                source: Self.hostScript(revision, streaming: false),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true, in: Self.world))
        navigation = webView.loadHTMLString(document.renderedHTML, baseURL: nil)
        loadTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, let self, self.revision == revision, !self.isReady else {
                return
            }
            self.onFailure?(revision, "网页未能完成加载，请重试生成。")
        }
    }

    public func beginStream(title: String, revision: UUID) {
        loadTimeout?.cancel()
        streamPump?.cancel()
        streamPump = nil
        webView.stopLoading()
        self.revision = revision
        isReady = false
        allowInitialNavigation = true
        streaming = true
        contentHeight = 0
        onContentHeight?(revision, 0)
        streamHostReady = false
        streamEnded = false
        receivedStreamContent = false
        pendingHTML = ""
        expectedURL = nil
        snapshot = ["completed": 0, "progress": 1.0, "playing": false, "follow": false]
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(
            WKUserScript(
                source: Self.hostScript(revision, streaming: true), injectionTime: .atDocumentStart,
                forMainFrameOnly: true, in: Self.world))
        webView.isHidden = false
        // Complete the host navigation first. Subsequent network chunks mutate a live DOM,
        // so WebKit cannot defer painting until the model closes the document.
        navigation = webView.loadHTMLString(
            HTMLDocument.streamPrefix(title: title) + HTMLDocument.streamSuffix, baseURL: nil)
    }
    public func appendHTML(_ chunk: String) {
        guard streaming, !streamEnded else { return }
        if !receivedStreamContent, !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            receivedStreamContent = true
            onStreamStarted?(revision)
        }
        pendingHTML += chunk
        pumpStream()
    }
    public func finishStream() {
        guard streaming, !streamEnded else { return }
        streamEnded = true
        let token = revision
        loadTimeout?.cancel()
        loadTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, let self, self.revision == token, !self.isReady else { return }
            self.onFailure?(token, "HTML 已接收完，但页面初始化超时；已保留收到的内容，可重试生成。")
        }
        pumpStream()
    }
    private func pumpStream() {
        guard streaming, streamHostReady, streamPump == nil else { return }
        let token = revision
        streamPump = Task { [weak self] in
            guard let self else { return }
            do {
                while self.revision == token && self.streaming && !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 40_000_000)
                    let chunk = self.pendingHTML
                    let complete = self.streamEnded
                    self.pendingHTML = ""
                    if !chunk.isEmpty || complete {
                        _ = try await self.webView.callAsyncJavaScript(
                            "return await window.__guiHost.appendHTML(chunk, complete)",
                            arguments: ["chunk": chunk, "complete": complete], in: nil,
                            contentWorld: Self.world)
                    }
                    guard token == self.revision, !Task.isCancelled else { return }
                    if complete {
                        self.streaming = false
                        break
                    }
                    // EOF may arrive while awaiting the last WebKit commit. Even if no
                    // text remains, run another iteration to deliver that completion flag.
                    if self.pendingHTML.isEmpty && !self.streamEnded { break }
                }
            } catch {
                guard token == self.revision, !Task.isCancelled else { return }
                self.onFailure?(token, "HTML 增量绘制失败，请重试。")
            }
            if token == self.revision { self.streamPump = nil }
        }
    }

    /// Both windows receive the same native playhead, so playback and slider changes stay in sync.
    public func present(
        completed: Int, progress: Double = 1, playing: Bool = false, follow: Bool = false
    ) {
        snapshot = [
            "completed": completed, "progress": min(1, max(0, progress)), "playing": playing,
            "follow": follow,
        ]
        applySnapshot()
    }
    public func clear() {
        revision = UUID()
        loadTimeout?.cancel()
        webView.stopLoading()
        streamPump?.cancel()
        streamPump = nil
        pendingHTML = ""
        streaming = false
        streamHostReady = false
        expectedURL = nil
        webView.isHidden = true
        isReady = false
        contentHeight = 0
        onContentHeight?(revision, 0)
    }
    private func applySnapshot() {
        guard isReady else { return }
        let state = snapshot
        let token = revision
        Task { [weak self] in
            guard let self, self.revision == token, self.isReady else { return }
            _ = try? await self.webView.callAsyncJavaScript(
                "window.__guiHost.present(state)", arguments: ["state": state], in: nil,
                contentWorld: Self.world)
        }
    }

    public func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any],
            body["revision"] as? String == revision.uuidString, let kind = body["kind"] as? String
        else { return }
        switch kind {
        case "streamHostReady":
            streamHostReady = true
            pumpStream()
        case "firstContent": onFirstContent?(revision)
        case "userScroll": onUserScroll?()
        case "contentHeight":
            if let height = body["height"] as? Double, height.isFinite, height >= 0 {
                contentHeight = min(height, 1_000_000)
                onContentHeight?(revision, contentHeight)
            }
        case "ready":
            guard !isReady else { return }
            isReady = true
            loadTimeout?.cancel()
            if let html = body["html"] as? String { onNormalizedHTML?(revision, html) }
            let labels = Array((body["labels"] as? [String] ?? ["页面"]).prefix(40))
            applySnapshot()
            webView.isHidden = false
            onReady?(revision, labels)
        case "followup":
            if let value = body["value"] as? String,
                !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.count <= 3000
            {
                onFollowup?(value)
            }
        case "link":
            if let value = body["value"] as? String, let url = HTMLDocument.safeURL(value) {
                onOpenURL?(url)
            }
        case "warning":
            if let value = body["value"] as? String { onWarning?(String(value.prefix(300))) }
        default: break
        }
    }

    public func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        // Only our initial in-memory document may navigate. Links are mediated by trusted clicks.
        if allowInitialNavigation, action.targetFrame?.isMainFrame == true,
            action.request.url == expectedURL
                || (expectedURL == nil
                    && (action.request.url == nil
                        || action.request.url?.absoluteString == "about:blank"))
        {
            allowInitialNavigation = false
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }
    public func webView(
        _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error
    ) {
        guard navigation === self.navigation else { return }
        onFailure?(revision, error.localizedDescription)
    }
    public func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        guard (error as NSError).code != NSURLErrorCancelled, navigation === self.navigation else {
            return
        }
        onFailure?(revision, error.localizedDescription)
    }
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onFailure?(revision, "网页渲染进程已结束，请重试生成。")
    }
    public func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? { nil }
    public func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void
    ) { completionHandler() }
    public func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void
    ) { completionHandler(false) }
    public func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) { completionHandler(nil) }

    private static func hostScript(_ revision: UUID, streaming: Bool) -> String {
        #"""
        (() => {
          const revision = "\#(revision.uuidString)";
          const streaming = \#(streaming ? "true" : "false");
          const send = payload => window.webkit.messageHandlers.canvas.postMessage({revision, ...payload});
          let sections = [], animations = new Map(), inertStates = new Map(), lastActive = -1;
          const editableTarget = target => target instanceof Element && !!target.closest('input,textarea,[contenteditable=""],[contenteditable="true"]');
          // The result is an interactive surface, not a text document. Keep form editing.
          document.addEventListener('selectstart', event => {
            if (!editableTarget(event.target)) event.preventDefault();
          }, true);
          document.addEventListener('keydown', event => {
            if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'a' && !editableTarget(event.target)) event.preventDefault();
          }, true);
          document.addEventListener('dragstart', event => {
            if (!editableTarget(event.target)) event.preventDefault();
          }, true);
          document.addEventListener('click', event => {
            const element = event.target instanceof Element ? event.target : event.target?.parentElement;
            const action = element?.closest('[data-prompt]');
            const link = element?.closest('a[href]');
            if (!action && !link) return;
            event.preventDefault();
            if (!event.isTrusted) return;
            if (action) {
              if (action.disabled || action.closest('[inert]')) return;
              send({kind:'followup', value:action.getAttribute('data-prompt') || ''});
              return;
            }
            const href = link.getAttribute('href') || '';
            if (href.startsWith('#')) {
              try { document.getElementById(decodeURIComponent(href.slice(1)))?.scrollIntoView({behavior:'smooth'}); } catch {}
            } else if (/^https?:\/\//i.test(href)) { send({kind:'link', value:href}); }
          }, true);
          document.addEventListener('submit', event => event.preventDefault(), true);
          window.addEventListener('error', event => send({kind:'warning', value:event.message || '页面脚本出错'}));
          window.addEventListener('unhandledrejection', event => send({kind:'warning', value:String(event.reason || '页面脚本出错')}));
          function present(state) {
            const done = Math.max(0, Number(state.completed) || 0);
            sections.forEach((el, i) => {
              const active = state.playing && i === done;
              const pending = state.playing && i > done;
              el.toggleAttribute('data-gui-pending', pending);
              el.inert = pending ? true : inertStates.get(el);
              if (active) {
                if (!animations.has(el)) {
                  const animation = el.animate([{opacity:0},{opacity:1}], {duration:1000,fill:'both'});
                  animation.pause(); animations.set(el, animation);
                }
                animations.get(el).currentTime = Math.min(1, Math.max(0, state.progress)) * 1000;
              } else if (animations.has(el)) { animations.get(el).cancel(); animations.delete(el); }
            });
            if (state.playing && state.follow && lastActive !== done && sections[done]) {
              const rect = sections[done].getBoundingClientRect();
              if (rect.bottom > innerHeight || rect.top < 0) sections[done].scrollIntoView({block:'nearest',behavior:'instant'});
            }
            lastActive = state.playing ? done : -1;
          }
          let source = '', tree = [], firstReported = false, finished = false, normalizedHTML = '';
          let sizeTimer = 0, lastContentHeight = -1, sizeObserver, sizeMutations;
          let surfaceShell = 'data-gui-surface-shell', surfaceCard = 'data-gui-surface-card';
          let previousShell, previousCard;
          function fitContentSurface() {
            const main = document.querySelector('body > main');
            const children = main ? [...main.children].filter(el => !['STYLE','SCRIPT','TEMPLATE'].includes(el.tagName)) : [];
            const hasOwnText = main && [...main.childNodes].some(node => node.nodeType === 3 && node.textContent.trim());
            const card = children.length === 1 && !hasOwnText && children[0].matches('section,article,div') ? children[0] : null;
            const style = card && getComputedStyle(card);
            // Flatten only a separate, painted card, never an ordinary text/layout group.
            // Changing attributes only on identity changes avoids a MutationObserver loop.
            const painted = style && style.display !== 'none' && (style.backgroundImage !== 'none' || !['transparent','rgba(0, 0, 0, 0)'].includes(style.backgroundColor));
            const shell = painted ? main : null, surface = painted ? card : null;
            if (previousShell !== shell) {
              previousShell?.removeAttribute(surfaceShell);
              shell?.setAttribute(surfaceShell, ''); previousShell = shell;
            }
            if (previousCard !== surface) {
              previousCard?.removeAttribute(surfaceCard);
              surface?.setAttribute(surfaceCard, ''); previousCard = surface;
            }
          }
          function hasVisibleContent() {
            if (document.body.innerText.trim()) return true;
            return [...document.body.querySelectorAll('svg path,svg rect,svg circle,svg ellipse,svg line,svg polyline,svg polygon,img,canvas,input,button')].some(el => {
              const box = el.getBoundingClientRect(), style = getComputedStyle(el);
              return box.width > 0 && box.height > 0 && style.visibility !== 'hidden' && style.display !== 'none';
            });
          }
          function reportContentHeight() {
            clearTimeout(sizeTimer); sizeTimer = 0;
            fitContentSurface();
            let height = 0;
            if (hasVisibleContent()) {
              const root = document.querySelector('main') || document.body;
              height = Math.max(document.body.getBoundingClientRect().bottom, root.getBoundingClientRect().bottom) + scrollY;
              // Absolute-positioned diagrams can have a zero-height flow container.
              if (root.getBoundingClientRect().height < 1) {
                for (const child of root.querySelectorAll('*')) height = Math.max(height, child.getBoundingClientRect().bottom + scrollY);
              }
              height = Math.max(1, Math.ceil(height));
            }
            if (height !== lastContentHeight) {
              lastContentHeight = height;
              send({kind:'contentHeight', height});
            }
          }
          function scheduleContentHeight() {
            if (!sizeTimer) sizeTimer = setTimeout(reportContentHeight, 16);
          }
          let followFrame = 0, followTimer = 0, outputResizeObserver, followingOutput = true;
          function stopOutputFollow() {
            if (!streaming || finished || !followingOutput) return;
            followingOutput = false;
            cancelAnimationFrame(followFrame); clearTimeout(followTimer);
            followFrame = 0; followTimer = 0;
            outputResizeObserver?.disconnect();
            send({kind:'userScroll'});
          }
          // A scroll event alone cannot distinguish user intent from our own scrollTo.
          // Only trusted input cancels following, and it stays cancelled for this run.
          document.addEventListener('wheel', event => {
            if (event.isTrusted && (event.deltaX || event.deltaY)) stopOutputFollow();
          }, {capture:true, passive:true});
          document.addEventListener('touchmove', event => {
            if (event.isTrusted) stopOutputFollow();
          }, {capture:true, passive:true});
          document.addEventListener('keydown', event => {
            if (!event.isTrusted || event.defaultPrevented || event.metaKey || event.ctrlKey || event.altKey) return;
            if (event.target instanceof Element && event.target.closest('input,textarea,select,button,[contenteditable="true"],[role="slider"]')) return;
            if (['ArrowUp','ArrowDown','PageUp','PageDown','Home','End',' '].includes(event.key)) stopOutputFollow();
          });
          function scrollOutputToEnd() {
            cancelAnimationFrame(followFrame); clearTimeout(followTimer);
            followFrame = 0; followTimer = 0;
            if (!followingOutput) return;
            const root = document.scrollingElement;
            const main = document.querySelector('main');
            for (const target of new Set([root, main].filter(Boolean))) {
              if (target === root || /^(auto|scroll)$/.test(getComputedStyle(target).overflowY)) {
                target.scrollTo({top:target.scrollHeight, left:target.scrollLeft, behavior:'instant'});
              }
            }
          }
          function scheduleOutputFollow() {
            if (!streaming || !followingOutput || followFrame) return;
            followFrame = requestAnimationFrame(scrollOutputToEnd);
            // A hidden window may throttle animation frames before its first presentation.
            followTimer = setTimeout(scrollOutputToEnd, 100);
          }
          const scriptKinds = new WeakMap();
          const parser = new DOMParser();
          // Preserve live nodes and only apply changes in the source. User edits and local
          // interaction state survive the arrival of later chunks.
          function compatible(a, b) {
            return a.nodeType === b.nodeType && a.nodeName === b.nodeName && a.namespaceURI === b.namespaceURI;
          }
          function sync(parent, previous, desired) {
            const next = [];
            desired.forEach((node, i) => {
              let entry = previous[i];
              if (!entry || !compatible(entry.source, node)) {
                const real = document.importNode(node, false);
                if (node.nodeType === 1 && node.tagName === 'SCRIPT') real.type = 'application/x-gui-pending';
                if (entry) { entry.real.replaceWith(real); } else { parent.appendChild(real); }
                entry = {real, source:node.cloneNode(false), children:[]};
              } else if (node.nodeType === 3 || node.nodeType === 8) {
                if (entry.source.nodeValue !== node.nodeValue) entry.real.nodeValue = node.nodeValue;
              } else if (node.nodeType === 1) {
                for (const attr of entry.source.attributes) {
                  if (!node.hasAttribute(attr.name)) entry.real.removeAttribute(attr.name);
                }
                for (const attr of node.attributes) {
                  if (entry.source.getAttribute(attr.name) !== attr.value) entry.real.setAttribute(attr.name, attr.value);
                }
              }
              if (node.nodeType === 1) {
                // Parsed scripts stay inert until the response is complete. Incomplete JS
                // is never evaluated, and repeated DOM patches cannot run it twice.
                if (node.tagName === 'SCRIPT') { scriptKinds.set(entry.real, node.getAttribute('type') || ''); entry.real.type = 'application/x-gui-pending'; }
                entry.children = sync(entry.real, entry.children, [...node.childNodes]);
              }
              entry.source = node.cloneNode(false); next.push(entry);
            });
            previous.slice(desired.length).forEach(entry => entry.real.remove());
            return next;
          }
          function sourcePrefix(value, complete) {
            if (complete) return value;
            // Raw-text elements do not render meaningful partial content. Retain the last
            // complete stylesheet, and wait for a closing script/style tag before inserting it.
            let cut = value.length;
            for (const tag of ['style','script','textarea','title']) {
              const open = value.toLowerCase().lastIndexOf('<' + tag);
              const close = value.toLowerCase().lastIndexOf('</' + tag + '>');
              if (open > close) cut = Math.min(cut, open);
            }
            const prefix = value.slice(0, cut);
            // An incomplete start tag must not appear as literal text or reset the parent.
            const open = prefix.lastIndexOf('<'), close = prefix.lastIndexOf('>');
            return open > close ? prefix.slice(0, open) : prefix;
          }
          function appendHTML(chunk, complete) {
            if (finished) return;
            source += chunk;
            const input = sourcePrefix(source, complete);
            // Accept both body fragments and exported full documents. CSP remains in the
            // host head; model meta/base/title elements are never installed.
            const parsed = parser.parseFromString(input, 'text/html');
            const nodes = [...parsed.head.children].filter(el => ['STYLE','SCRIPT'].includes(el.tagName));
            nodes.push(...parsed.body.childNodes);
            const forbidden = new Set(['META','BASE','LINK','TITLE','IFRAME','OBJECT','EMBED']);
            const desired = [];
            let mainSeen = false;
            for (const node of nodes) {
              // The HTML protocol has one primary main. Model narration between two
              // documents is not UI content; stop at that boundary instead of concatenating.
              if (node.nodeType === 8 && node.nodeValue.trim() === 'gui:end') break;
              if (node.nodeType === 3 && node.textContent.trim()) {
                if (mainSeen) break;
                continue;
              }
              if (node.nodeType === 1 && node.tagName === 'MAIN') {
                if (mainSeen) break;
                mainSeen = true;
              }
              if (node.nodeType !== 1 || !forbidden.has(node.tagName)) desired.push(node);
            }
            for (const node of desired) {
              if (node.nodeType === 1) node.querySelectorAll('meta,base,link,title,iframe,object,embed').forEach(el => el.remove());
            }
            normalizedHTML = desired.map(node => node.nodeType === 1 ? node.outerHTML : node.nodeType === 8 ? '<!--' + node.nodeValue + '-->' : node.textContent).join('');
            tree = sync(document.body, tree, desired);
            if (!firstReported && hasVisibleContent()) {
              firstReported = true;
              let reported = false;
              const report = () => { if (!reported) { reported = true; send({kind:'firstContent'}); } };
              requestAnimationFrame(report); setTimeout(report, 100);
            }
            if (complete) {
              finished = true;
              // Execute complete inline scripts once, in page world. The isolated bridge
              // stays unavailable to generated code. Native layout/reveal flags are not used.
              for (const script of [...document.querySelectorAll('script[type="application/x-gui-pending"]')]) {
                const code = script.textContent;
                const kind = scriptKinds.get(script) || '';
                if (!['','text/javascript','application/javascript','module'].includes(kind.toLowerCase())) { script.type = kind; continue; }
                if (!code.trim()) continue;
                const live = document.createElement('script'); if (kind) live.type = kind; live.textContent = code;
                script.replaceWith(live);
              }
              document.dispatchEvent(new Event('DOMContentLoaded', {bubbles:true}));
              window.dispatchEvent(new Event('load'));
              ready();
              outputResizeObserver?.disconnect();
            }
            // Includes layout created by the final script. After EOF there are no scroll
            // observers left, so reading, expanding details, and manual scrolling stay put.
            scheduleOutputFollow();
            scheduleContentHeight();
          }
          window.__guiHost = Object.freeze({present, appendHTML});
          function ready() {
            sections = [...document.querySelectorAll('[data-reveal]')].filter(el => !el.parentElement?.closest('[data-reveal]')).slice(0,40);
            if (!sections.length) {
              const root = document.querySelector('main') || document.body;
              sections = [...root.children].filter(el => !['SCRIPT','STYLE','LINK','META','NOSCRIPT'].includes(el.tagName)).slice(0,40);
              if (!sections.length) sections = [root];
            }
            sections.forEach(el => inertStates.set(el, el.inert));
            present({completed:streaming ? sections.length : 0,progress:0,playing:!streaming,follow:false});
            send({kind:'ready', ...(streaming ? {html:normalizedHTML} : {}), labels:sections.map(el => (el.getAttribute('aria-label') || el.querySelector('h1,h2,h3')?.textContent || el.textContent || '页面分区').trim().slice(0,50))});
          }
          function boot() {
            // Separate from auto-follow: manual scrolling must not disable size updates.
            // The native host keeps a fixed maximum WebKit viewport while clipping its
            // window to this natural body height, avoiding vh/resize feedback loops.
            sizeObserver = new ResizeObserver(scheduleContentHeight);
            sizeObserver.observe(document.body);
            sizeMutations = new MutationObserver(scheduleContentHeight);
            sizeMutations.observe(document.body, {subtree:true,childList:true,characterData:true,attributes:true});
            document.addEventListener('load', scheduleContentHeight, true);
            scheduleContentHeight();
            if (streaming) {
              outputResizeObserver = new ResizeObserver(() => { if (!finished) scheduleOutputFollow(); });
              outputResizeObserver.observe(document.body);
              send({kind:'streamHostReady'});
            } else ready();
          }
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', boot, {once:true}); else boot();
        })();
        """#
    }
}

@MainActor
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var owner: HTMLPageRenderer?
    package init(_ owner: HTMLPageRenderer) { self.owner = owner }
    package func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) { owner?.userContentController(controller, didReceive: message) }
}
