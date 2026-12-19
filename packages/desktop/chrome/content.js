// Runs in the extension's isolated world. Only the native input layer dispatches events.
(() => {
  const runtime = globalThis.chrome.runtime;
  if (window !== top || !/^https?:$/.test(location.protocol) || globalThis.openHootObserver) return;
  globalThis.openHootObserver = true;

  const roles = new Map([
    ["button", "button"],
    ["a", "link"],
    ["summary", "button"],
    ["textarea", "textfield"],
    ["select", "combobox"],
    ["dialog", "dialog"],
    ["canvas", "canvas"],
    ["svg", "image"],
    ["video", "video"],
  ]);
  const inputRoles = new Map([
    ["checkbox", "checkbox"],
    ["radio", "radio"],
    ["range", "slider"],
    ["number", "spinbutton"],
    ["search", "searchfield"],
    ["submit", "button"],
    ["button", "button"],
    ["reset", "button"],
    ["image", "button"],
  ]);
  const supported = new Set([
    ...roles.values(),
    ...inputRoles.values(),
    "tab",
    "option",
    "menuitem",
    "switch",
  ]);
  const surfaces = new Set(["dialog", "canvas", "image", "video"]);
  const sensitive =
    'input:is([type="password"],[type="hidden"],[type="file"]),[autocomplete*="password" i],[autocomplete*="cc-" i],[autocomplete~="one-time-code" i]';
  const hidden = '[hidden],[inert],[aria-hidden="true" i]';
  const editor =
    'input,textarea,select,[contenteditable]:not([contenteditable="false" i]),[role="textbox"],[role="searchbox"],[role="combobox"]';

  function roleOf(node) {
    const role = node.getAttribute("role");
    if (role === "textbox" || (node.hasAttribute("contenteditable") && node.isContentEditable))
      return "textfield";
    if (role === "searchbox") return "searchfield";
    if (supported.has(role)) return role;
    if (node.localName === "input") return inputRoles.get(node.type) ?? "textfield";
    if (node.localName === "a" && !node.hasAttribute("href")) return;
    return roles.get(node.localName);
  }

  function ancestor(node, selector) {
    while (node) {
      const match = node.closest(selector);
      if (match) return match;
      node = node.getRootNode().host;
    }
  }

  function focused() {
    let node = document.activeElement;
    while (node?.shadowRoot?.activeElement) node = node.shadowRoot.activeElement;
    return node;
  }

  function viewport() {
    const view = window.visualViewport;
    return {
      left: view?.offsetLeft ?? 0,
      top: view?.offsetTop ?? 0,
      width: Math.round(view?.width ?? innerWidth),
      height: Math.round(view?.height ?? innerHeight),
    };
  }

  function visible(node, view) {
    if (
      !node.isConnected ||
      ancestor(node, hidden) ||
      !node.checkVisibility?.({
        checkOpacity: true,
        checkVisibilityCSS: true,
        contentVisibilityAuto: true,
      })
    )
      return;
    const rect = node.getBoundingClientRect();
    const x = Math.max(0, Math.ceil(rect.left - view.left));
    const y = Math.max(0, Math.ceil(rect.top - view.top));
    const w = Math.min(view.width, Math.floor(rect.right - view.left)) - x;
    const h = Math.min(view.height, Math.floor(rect.bottom - view.top)) - y;
    if (w > 2 && h > 2) return { x, y, w, h };
  }

  // Do not serialize form values, editor text, hidden descendants or the full document.
  function text(node, view) {
    if (!node || ancestor(node, editor)) return "";
    const reader = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
    let result = "";
    for (let i = 0; i < 24 && result.length < 160; i++) {
      const part = reader.nextNode();
      if (!part) break;
      const owner = part.parentElement;
      if (owner && !ancestor(owner, editor) && visible(owner, view)) {
        result += " " + part.data.slice(0, 160);
      }
    }
    return result.trim();
  }

  function label(node, view, role) {
    const reference = node.getAttribute("aria-labelledby")?.trim().split(/\s+/, 1)[0];
    const value =
      node.getAttribute("aria-label") ||
      (reference && text(node.getRootNode().getElementById(reference), view)) ||
      text(node.labels?.[0], view) ||
      node.getAttribute("placeholder") ||
      node.getAttribute("title") ||
      node.getAttribute("alt") ||
      (surfaces.has(role) ? "" : text(node, view));
    return Array.from(value.slice(0, 256).replace(/\s+/g, " ").trim()).slice(0, 72).join("");
  }

  // Descendant icons and text can receive the pointer on behalf of a button.
  // A second interactive control or an overlay cannot.
  function hit(node, x, y) {
    let target = document.elementFromPoint(x, y);
    for (let depth = 0; target?.shadowRoot && depth < 16; depth++) {
      const nested = target.shadowRoot.elementFromPoint(x, y);
      if (!nested || nested === target) break;
      target = nested;
    }
    while (target) {
      if (target === node) return true;
      const role = roleOf(target);
      if (role && !surfaces.has(role)) return false;
      target = target.parentElement ?? target.getRootNode().host;
    }
    return false;
  }

  function inspect(node, view, active) {
    if (!node.isConnected) return;
    const role = roleOf(node);
    if (!role || ancestor(node, sensitive)) return;
    const rect = visible(node, view);
    if (!rect) return;
    const x = view.left + rect.x + rect.w / 2;
    const y = view.top + rect.y + rect.h / 2;
    if (!hit(node, x, y)) return;
    const item = {
      role,
      label: label(node, view, role),
      ...rect,
      focused: node === active,
      disabled: !!ancestor(node, ':disabled,[aria-disabled="true" i],[readonly]'),
    };
    const checked = node.getAttribute("aria-checked");
    if (checked === "true" || checked === "false") item.checked = checked === "true";
    else if (node.localName === "input" && ["checkbox", "radio"].includes(node.type))
      item.checked = node.checked;
    return item;
  }

  let watch, last, listeners, renewal, pending, expires;
  const observer = new MutationObserver(schedule);
  const changes = { childList: true, characterData: true, attributes: true, subtree: true };

  // Action destinations and state changes matter even when a page reuses the
  // same element. Keep these comparison values local, including link URLs.
  function identity(node, item) {
    return JSON.stringify([
      item,
      node.getAttribute("href"),
      node.getAttribute("formaction"),
      node.getAttribute("aria-pressed"),
      node.getAttribute("aria-selected"),
      node.getAttribute("aria-expanded"),
    ]);
  }

  function collect(view, active, previous) {
    observer.disconnect();
    const nodes = new Map();
    let serial = previous?.serial ?? 0;
    const items = [];
    const seen = new Set();
    let remaining = 4096;
    let candidates = 384;
    function add(node) {
      if (!node || seen.has(node) || !roleOf(node) || items.length >= 64) return;
      seen.add(node);
      candidates--;
      const item = inspect(node, view, active);
      if (item) {
        // Only a continuously visible, unchanged node can keep its handle.
        // Never assign the ID of a removed node to a lookalike.
        const signature = identity(node, item);
        const old = previous?.nodes.get(node);
        const handle = old?.signature === signature ? old : { id: ++serial, signature };
        nodes.set(node, handle);
        items.push({ ...item, id: handle.id });
      }
    }
    add(active);
    const roots = [document];
    // A bounded walk avoids materializing a page-wide query on every mutation.
    for (const root of roots) {
      observer.observe(root, changes);
      const reader = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
      while (remaining-- > 0 && candidates > 0 && items.length < 64) {
        const node = reader.nextNode();
        if (!node) break;
        if (node.shadowRoot && roots.length < 32) roots.push(node.shadowRoot);
        add(node);
      }
    }
    return { items, nodes, serial };
  }

  function send(message) {
    runtime.sendMessage(message).catch(() => {
      if (message.watch === watch) stop();
    });
  }

  function activePage() {
    return (
      document.visibilityState === "visible" &&
      document.hasFocus() &&
      !ancestor(focused(), sensitive)
    );
  }

  function publish(heartbeat) {
    clearTimeout(pending);
    pending = null;
    if (!watch) return;
    if (Date.now() >= expires) return stop();
    if (!activePage()) {
      observer.disconnect();
      if (last || heartbeat) send({ type: "clear", watch });
      last = null;
      return;
    }
    const view = viewport();
    const previous =
      last?.url === location.href && JSON.stringify(view) === JSON.stringify(last.view)
        ? last
        : null;
    const { items, nodes, serial } = collect(view, focused(), previous);
    const same =
      previous &&
      previous.nodes.size === nodes.size &&
      items.every((item, index) => item.id === previous.items[index].id);
    if (!same) {
      const revision =
        previous?.revision ??
        Array.from(crypto.getRandomValues(new Uint32Array(2)), (part) =>
          part.toString(16).padStart(8, "0"),
        ).join("");
      last = { nodes, items, serial, revision, url: location.href, view };
    }
    if (heartbeat || !same) {
      send({
        type: "page",
        watch,
        revision: last.revision,
        width: view.width,
        height: view.height,
        items,
      });
    }
  }

  let nextScan = 0;
  let editorHit;
  let publishEdit = false;
  function schedule() {
    if (!watch || pending != null) return;
    // Run the first change on the next tick. Coalesce bursts without waiting
    // for a busy page to become quiet.
    pending = setTimeout(
      () => {
        nextScan = performance.now() + 60;
        const force = publishEdit;
        publishEdit = false;
        publish(force);
      },
      Math.max(0, nextScan - performance.now()),
    );
  }

  function locate(message) {
    if (
      !watch ||
      watch !== message.watch ||
      Date.now() >= expires ||
      !last ||
      last.revision !== message.revision ||
      !Number.isInteger(message.id) ||
      !activePage() ||
      last.url !== location.href
    )
      return false;
    const entry = Array.from(last.nodes).find(([, handle]) => handle.id === message.id);
    if (!entry) return false;
    const [node, handle] = entry;
    const view = viewport();
    if (JSON.stringify(view) !== JSON.stringify(last.view)) return false;
    const item = inspect(node, view, focused());
    const ok =
      !!item &&
      !item.disabled &&
      !surfaces.has(item.role) &&
      identity(node, item) === handle.signature;
    if (ok && item.focused && ["textfield", "searchfield", "spinbutton"].includes(item.role)) {
      editorHit = { handle, expires: performance.now() + 500 };
    }
    return ok;
  }

  function stop() {
    listeners?.abort();
    observer.disconnect();
    clearTimeout(renewal);
    clearTimeout(pending);
    nextScan = 0;
    editorHit = undefined;
    publishEdit = false;
    watch = last = pending = listeners = null;
  }

  function renew(token) {
    if (token !== watch || Date.now() >= expires) {
      stop();
      watch = token;
      listeners = new AbortController();
      const options = { signal: listeners.signal, capture: true, passive: true };
      for (const name of [
        "scroll",
        "resize",
        "focus",
        "blur",
        "change",
        "transitionend",
        "animationend",
        "load",
        "hashchange",
        "popstate",
      ]) {
        window.addEventListener(name, schedule, options);
      }
      // One wake-up after a hit-tested edit, even if the surrounding controls
      // did not change. The normal page report contains no input event data.
      window.addEventListener(
        "input",
        (event) => {
          if (!editorHit || !event.isTrusted || event.isComposing) return;
          const hit = editorHit;
          editorHit = undefined;
          if (
            performance.now() > hit.expires ||
            last?.nodes.get(focused()) !== hit.handle ||
            !activePage()
          )
            return;
          publishEdit = true;
          schedule();
        },
        options,
      );
      window.visualViewport?.addEventListener("scroll", schedule, options);
      window.visualViewport?.addEventListener("resize", schedule, options);
      document.addEventListener("visibilitychange", schedule, options);
      window.addEventListener("pagehide", stop, options);
    }
    clearTimeout(renewal);
    expires = Date.now() + 3000;
    renewal = setTimeout(stop, 3000);
    publish(true);
  }

  runtime.onMessage.addListener((message, sender, reply) => {
    if (sender.id !== runtime.id || sender.tab) return;
    if (message?.type === "watch") {
      if (typeof message.watch === "string" && message.watch) renew(message.watch);
      else stop();
      reply({ ok: true });
    } else if (message?.type === "locate") {
      editorHit = undefined;
      const ok = locate(message);
      if (!ok) schedule();
      reply({ ok });
    }
  });
})();
