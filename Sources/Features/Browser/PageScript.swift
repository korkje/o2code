import WebKit

/// What runs in a page. All of it lives in a world of its own, which the page's scripts can't reach,
/// except the one look at React or Vue, which only the page's own world can see.
enum PageScript {
  static let world = WKContentWorld.world(name: "o2code")

  /// How many times the text shows, and which of them is selected. WebKit's own find says only
  /// whether there was one.
  static let count = #"""
    const needle = query.toLowerCase();
    if (!needle) return { count: 0, index: 0 };
    const selection = window.getSelection();
    const at = selection.rangeCount ? selection.getRangeAt(0) : null;
    const walker = document.createTreeWalker(document.body || document.documentElement, NodeFilter.SHOW_TEXT);
    let count = 0, index = 0;
    for (let node = walker.nextNode(); node && count < 10000; node = walker.nextNode()) {
      const parent = node.parentElement;
      if (!parent || /^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE)$/.test(parent.tagName)) continue;
      if (parent.checkVisibility && !parent.checkVisibility({ visibilityProperty: true })) continue;
      const text = node.data.toLowerCase();
      for (let from = text.indexOf(needle); from >= 0 && count < 10000; from = text.indexOf(needle, from + needle.length)) {
        count++;
        if (at && !index && (at.comparePoint(node, from) >= 0)) index = count;
      }
    }
    return { count, index: index || (count ? 1 : 0) };
    """#

  /// Picking: which elements and regions are marked, and the marks drawn over the page.
  static let pick = #"""
    if (!globalThis.o2) globalThis.o2 = (() => {
      let host, layer, hover = null, picks = [], regions = [], next = 1;
      const root = () => {
        if (host && host.isConnected) return layer;
        host = document.createElement('o2-marks');
        host.style.cssText = 'all:initial;position:fixed;inset:0;pointer-events:none;z-index:2147483647;display:block';
        layer = host.attachShadow({ mode: 'closed' });
        document.documentElement.appendChild(host);
        return layer;
      };
      const box = (rect, style, label) => {
        const div = document.createElement('div');
        div.style.cssText = `position:fixed;left:${rect.x}px;top:${rect.y}px;width:${rect.width}px;height:${rect.height}px;box-sizing:border-box;border-radius:3px;${style}`;
        root().appendChild(div);
        if (label) {
          const tag = document.createElement('div');
          tag.textContent = label;
          tag.style.cssText = `position:fixed;left:${Math.max(rect.x, 0)}px;top:${rect.y >= 20 ? rect.y - 19 : rect.y + 1}px;font:11px/16px -apple-system,sans-serif;padding:0 6px;border-radius:4px;background:#0a7aff;color:#fff;white-space:nowrap;max-width:260px;overflow:hidden;text-overflow:ellipsis`;
          root().appendChild(tag);
        }
      };
      const name = (element) => {
        let text = element.tagName.toLowerCase();
        if (element.id) text += '#' + element.id;
        else if (typeof element.className === 'string' && element.className.trim()) text += '.' + element.className.trim().split(/\s+/)[0];
        return text;
      };
      const rectOf = (element) => { const r = element.getBoundingClientRect(); return { x: r.x, y: r.y, width: r.width, height: r.height }; };
      const inView = (r) => ({ x: r.x - scrollX, y: r.y - scrollY, width: r.width, height: r.height });
      const draw = () => {
        root().replaceChildren();
        for (const region of regions) box(inView(region), 'border:2px dashed #0a7aff;background:rgba(10,122,255,.08)');
        picks = picks.filter((pick) => pick.element.isConnected);
        for (const pick of picks) box(rectOf(pick.element), 'border:2px solid #0a7aff;background:rgba(10,122,255,.12)', name(pick.element));
        if (hover && hover.isConnected) box(rectOf(hover), 'border:1px solid #0a7aff;background:rgba(10,122,255,.06)', name(hover));
      };
      const at = (x, y) => {
        let element = document.elementFromPoint(x, y);
        while (element && element.shadowRoot) {
          const inner = element.shadowRoot.elementFromPoint(x, y);
          if (!inner || inner === element) break;
          element = inner;
        }
        return element === host ? null : element;
      };
      const state = () => ({ picked: picks.length, regions: regions.length, hover: hover ? name(hover) : '' });
      const toggle = (element, adding) => {
        const found = picks.findIndex((pick) => pick.element === element);
        if (found >= 0 && (adding || picks.length === 1)) picks.splice(found, 1);
        else if (found < 0 && adding) picks.push({ element, id: next++ });
        else picks = [{ element, id: found >= 0 ? picks[found].id : next++ }];
        if (!adding) regions = [];
      };
      const selector = (element) => {
        const unique = (text) => { try { return element.getRootNode().querySelectorAll(text).length === 1; } catch { return false; } };
        const parts = [];
        for (let node = element; node && node.nodeType === 1 && parts.length < 12; node = node.parentElement) {
          if (node.id && unique('#' + CSS.escape(node.id))) { parts.unshift('#' + CSS.escape(node.id)); break; }
          let part = node.tagName.toLowerCase();
          const same = node.parentElement ? [...node.parentElement.children].filter((child) => child.tagName === node.tagName) : [];
          if (same.length > 1) part += `:nth-of-type(${same.indexOf(node) + 1})`;
          parts.unshift(part);
          if (node === document.body) break;
        }
        return parts.join(' > ');
      };
      const styles = (element) => {
        const computed = getComputedStyle(element);
        const skip = new Set(['', 'none', 'normal', 'auto', '0px', 'static', 'visible', 'rgba(0, 0, 0, 0)', 'start', 'stretch', 'row']);
        const names = ['display', 'position', 'width', 'height', 'margin', 'padding', 'color', 'background-color', 'font-family', 'font-size',
          'font-weight', 'line-height', 'text-align', 'border', 'border-radius', 'flex-direction', 'justify-content', 'align-items', 'gap',
          'box-shadow', 'opacity', 'z-index', 'overflow'];
        return names.map((key) => [key, computed.getPropertyValue(key).trim()])
          .filter(([key, value]) => !skip.has(value) && !(key === 'border' && value.startsWith('0px')) && !(key === 'opacity' && value === '1'))
          .map(([key, value]) => `${key}: ${value};`).join('\n');
      };
      const redraw = () => draw();
      addEventListener('scroll', redraw, true);
      addEventListener('resize', redraw, true);
      return {
        hover(x, y) { hover = x < 0 ? null : at(x, y); draw(); return state(); },
        click(x, y, adding) { const element = at(x, y); if (element) toggle(element, adding); draw(); return state(); },
        choose(adding) { if (hover) toggle(hover, adding); draw(); return state(); },
        walk(direction) {
          if (!hover || !hover.isConnected) hover = document.body;
          else {
            const to = direction === 'up' ? hover.parentElement : direction === 'down' ? hover.firstElementChild
              : direction === 'left' ? hover.previousElementSibling : hover.nextElementSibling;
            if (to && to !== host && to !== document.documentElement) hover = to;
          }
          hover.scrollIntoView({ block: 'nearest', inline: 'nearest' });
          draw();
          return state();
        },
        region(x1, y1, x2, y2) {
          const area = { left: Math.min(x1, x2), top: Math.min(y1, y2), right: Math.max(x1, x2), bottom: Math.max(y1, y2) };
          const inside = [...document.querySelectorAll('body *')].filter((element) => {
            const r = element.getBoundingClientRect();
            const x = r.x + r.width / 2, y = r.y + r.height / 2;
            return element !== host && r.width > 0 && r.height > 0 && x >= area.left && x <= area.right && y >= area.top && y <= area.bottom
              && (element.childElementCount === 0 || element.matches('a,button,[role=button]'));
          });
          const size = (element) => { const r = element.getBoundingClientRect(); return r.width * r.height; };
          inside.sort((a, b) => size(a) - size(b));
          for (const element of inside.slice(0, 20)) if (!picks.some((pick) => pick.element === element)) picks.push({ element, id: next++ });
          if (!inside.length) regions.push({ x: area.left + scrollX, y: area.top + scrollY, width: area.right - area.left, height: area.bottom - area.top });
          hover = null;
          draw();
          return state();
        },
        describe() {
          hover = null;
          draw();
          return {
            url: location.href, title: document.title.trim(), width: innerWidth, height: innerHeight,
            elements: picks.slice(0, 50).map((pick, index) => {
              pick.element.setAttribute('data-o2-pick', String(index));
              return { id: 'el_' + pick.id, tag: pick.element.tagName, selector: selector(pick.element),
                html: pick.element.outerHTML.replace(/ data-o2-pick="\d+"/g, '').slice(0, 500), styles: styles(pick.element), rect: rectOf(pick.element) };
            }),
            total: picks.length,
            regions: regions.map(inView)
          };
        },
        end() {
          removeEventListener('scroll', redraw, true);
          removeEventListener('resize', redraw, true);
          for (const element of document.querySelectorAll('[data-o2-pick]')) element.removeAttribute('data-o2-pick');
          host?.remove();
          delete globalThis.o2;
          return true;
        }
      };
    })();
    """#

  /// React and Vue keep what a component is on the element, where only the page's world sees it.
  static let components = #"""
    const found = {};
    for (const element of document.querySelectorAll('[data-o2-pick]')) {
      let component = null, source = null;
      const key = Object.keys(element).find((key) => key.startsWith('__reactFiber$'));
      for (let fiber = key ? element[key] : null, depth = 0; fiber && depth < 40; fiber = fiber.return, depth++) {
        const at = fiber._debugSource;
        if (!source && at) source = { fileName: at.fileName, lineNumber: at.lineNumber, columnNumber: at.columnNumber };
        const type = fiber.type;
        const name = type && typeof type !== 'string' && (type.displayName || type.name || type.render?.name);
        if (name) { component = name; if (source) source.functionName = name; break; }
      }
      const vue = element.__vueParentComponent?.type;
      if (!component && vue) { component = vue.name || vue.__name || null; if (vue.__file) source = { fileName: vue.__file, functionName: component }; }
      found[element.getAttribute('data-o2-pick')] = { component, source };
    }
    return found;
    """#
}
