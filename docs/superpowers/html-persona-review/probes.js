// Measured probes for the HTML persona review seat. Loaded by harness.html, which holds the
// report in a same-origin iframe (id "f"); every probe reads the frame's document and returns
// finding objects that carry the measured value and a selector, never an impression.
(function () {
  'use strict';
  const F = () => document.getElementById('f');
  const D = () => F().contentDocument;
  const W = () => F().contentWindow;
  const cs = (el) => W().getComputedStyle(el);
  const SEV = { M: 'MUST-FIX', S: 'SHOULD-FIX', C: 'CONSIDER' };
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));

  function sel(el) {
    const parts = [];
    for (let n = el; n && n.nodeType === 1 && n.parentElement; n = n.parentElement) {
      const tag = n.tagName.toLowerCase();
      if (n.id) { parts.unshift(tag + '#' + n.id); break; }
      let s = tag;
      const cls = [...n.classList].slice(0, 2);
      if (cls.length) s += '.' + cls.join('.');
      const same = [...n.parentElement.children].filter((x) => x.tagName === n.tagName);
      if (same.length > 1) s += ':nth-of-type(' + (same.indexOf(n) + 1) + ')';
      parts.unshift(s);
    }
    return parts.join(' > ');
  }
  const snip = (el) => (el.textContent || '').replace(/\s+/g, ' ').trim().slice(0, 40);
  function shown(el) {
    const r = el.getBoundingClientRect();
    if (r.width <= 1 || r.height <= 1) return false; // also drops visually-hidden text and closed groups
    const s = cs(el);
    return s.visibility !== 'hidden' && s.display !== 'none' && parseFloat(s.opacity) > 0;
  }
  const theme = () => D().documentElement.getAttribute('data-theme') || 'light';
  const view = () => parseInt(F().style.width) + 'px ' + theme();
  const page = () => W().location.pathname.split('/').pop();
  function mk(probe, sev, what, expected, el, measured, sure, extra) {
    return Object.assign({
      probe, severity: SEV[sev], what, expected, page: page(), view: view(), href: W().location.href,
      element: el ? sel(el) : '', text: el ? snip(el) : '', measured,
      confidence: sure === false ? 'may-be-mistaken' : 'sure',
    }, extra || {});
  }

  // ---- colour
  function rgba(s) {
    const m = (s || '').trim().match(/^rgba?\(([^)]+)\)$/); // anchored: `url(#g) rgb(...)` is not a colour
    if (!m) return null;
    const p = m[1].split(/[,\s/]+/).filter(Boolean).map(Number);
    return p.length < 3 || p.some(isNaN) ? null : [p[0], p[1], p[2], p.length > 3 ? p[3] : 1];
  }
  // fontSize of SVG text is in user units; a scaled viewBox draws it at ctm.a times that size
  const scaled = (px, ctm) => (ctm ? px * Math.hypot(ctm.a, ctm.b) : px);
  const over = (f, b) => [0, 1, 2].map((i) => f[i] * f[3] + b[i] * (1 - f[3])).concat([1]);
  function lum(c) {
    const l = c.slice(0, 3).map((v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); });
    return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2];
  }
  const ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); };
  const hex = (c) => '#' + c.slice(0, 3).map((v) => Math.round(v).toString(16).padStart(2, '0')).join('');
  function bgOf(el) {
    const layers = []; let indeterminate = false;
    for (let n = el; n && n.nodeType === 1; n = n.parentElement) {
      const s = cs(n);
      if (s.backgroundImage && s.backgroundImage !== 'none') indeterminate = true;
      const c = rgba(s.backgroundColor);
      if (!c) { indeterminate = true; continue; }
      if (c[3] > 0) layers.push(c);
      if (c[3] === 1) break;
    }
    let base = [255, 255, 255, 1];
    for (let i = layers.length - 1; i >= 0; i--) base = over(layers[i], base);
    return { c: base, indeterminate };
  }
  function opacityOf(el) {
    let o = 1;
    for (let n = el; n && n.nodeType === 1; n = n.parentElement) o *= parseFloat(cs(n).opacity);
    return o;
  }
  function mediaRules() {
    const out = [];
    for (const sh of D().styleSheets) {
      let rules; try { rules = sh.cssRules; } catch (e) { continue; }
      for (const r of rules) if (r.media) out.push(r.media.mediaText);
    }
    return out;
  }

  const P = {};

  P.contrast = function (th) {
    const out = []; let checked = 0, skipped = 0, passedUnverified = 0;
    const seen = new Set(), tw = D().createTreeWalker(D().body, 4);
    for (let t = tw.nextNode(); t; t = tw.nextNode()) {
      const el = t.parentElement;
      if (!el || seen.has(el) || !t.nodeValue.trim() || /^(SCRIPT|STYLE|NOSCRIPT)$/.test(el.tagName)) continue;
      seen.add(el);
      if (!shown(el)) continue;
      // SVG text is painted by `fill`, not `color`; a gradient or url() paint is not one colour
      const s = cs(el), svg = el.namespaceURI === 'http://www.w3.org/2000/svg';
      const fg0 = svg ? rgba(s.fill) : rgba(s.color);
      if (!fg0) { skipped++; continue; } // a colour syntax this probe does not parse: counted, never guessed
      const fo = parseFloat(s.fillOpacity);
      if (svg && !isNaN(fo)) fg0[3] *= fo;
      checked++;
      const bg = bgOf(el);
      const fg = over([fg0[0], fg0[1], fg0[2], fg0[3] * opacityOf(el)], bg.c);
      const r = ratio(fg, bg.c);
      const px0 = parseFloat(s.fontSize);
      const px = svg && el.getScreenCTM ? Math.round(scaled(px0, el.getScreenCTM()) * 10) / 10 : px0;
      const large = px >= 24 || (px >= 18.66 && parseInt(s.fontWeight) >= 700);
      const need = large ? th.contrastLarge : th.contrast;
      // a pass over SVG, a gradient or an image is a pass against the nearest solid colour only
      if (r >= need) { if (svg || bg.indeterminate) passedUnverified++; continue; }
      const sev = r < 3 ? 'M' : (!large && r < 4.5 ? 'S' : 'C');
      out.push([r, mk('contrast', sev, 'Text is hard to read against its background', 'at least ' + need + ':1', el,
        r.toFixed(2) + ':1 (' + hex(fg) + ' on ' + hex(bg.c) + ', ' + px + 'px' + (large ? ' large' : '') + ')',
        !bg.indeterminate && !svg)]); // SVG text may sit on a shape whose fill bgOf cannot see
    }
    out.sort((a, b) => a[0] - b[0]);
    const findings = out.map((x) => x[1]);
    (th.expectMedia || []).forEach((m) => {
      if (!mediaRules().some((x) => x.indexOf(m) >= 0)) {
        findings.push(mk('contrast', 'C', 'The stylesheet has no rule for ' + m + ', which this tool cannot emulate',
          'a @media (' + m + ') rule', null, 'none of ' + mediaRules().length + ' media rules'));
      }
    });
    return { probe: 'contrast', checked, findings, info: { skipped, passedUnverified } };
  };

  const TARGETS = 'a[href],button,input:not([type=hidden]),select,textarea,summary,[role=button],[role=tab],[tabindex]:not([tabindex="-1"])';
  P.targets = function (th) {
    const els = [...D().querySelectorAll(TARGETS)].filter(shown);
    const boxes = els.map((e) => e.getBoundingClientRect());
    const out = [];
    els.forEach((el, i) => {
      const b = boxes[i];
      if (b.width >= th.target && b.height >= th.target) return;
      const para = el.closest('p,li,td,dd');
      if (cs(el).display === 'inline' && para && para.textContent.trim().length > el.textContent.trim().length + 10) return; // a link in a sentence
      if (th.target <= 24) { // spacing exception: nothing else within a 24 px box around the centre
        const cx = b.left + b.width / 2, cy = b.top + b.height / 2;
        const crowded = boxes.some((o, j) => j !== i && o.left < cx + 12 && o.right > cx - 12 && o.top < cy + 12 && o.bottom > cy - 12);
        if (!crowded) return;
      }
      out.push(mk('targets', Math.min(b.width, b.height) < 24 ? 'S' : 'C', 'A control is smaller than the pointer target minimum',
        'at least ' + th.target + ' x ' + th.target + ' px', el, Math.round(b.width) + ' x ' + Math.round(b.height) + ' px'));
    });
    return { probe: 'targets', checked: els.length, findings: out };
  };

  P.reflow = function () {
    const de = D().documentElement, out = [], cw = de.clientWidth;
    const sev = parseInt(F().style.width) <= 320 ? 'C' : 'S';
    if (de.scrollWidth > cw + 1) {
      out.push(mk('reflow', sev, 'The page scrolls sideways', 'no horizontal scroll at this width', D().body,
        'scrollWidth ' + de.scrollWidth + ' > clientWidth ' + cw));
    }
    const wide = [], all = [...D().body.querySelectorAll('*')];
    all.forEach((el) => {
      if (!shown(el) || wide.some((w) => w.contains(el))) return;
      const r = el.getBoundingClientRect();
      if (r.right <= cw + 1 && r.left >= -1) return;
      for (let p = el.parentElement; p && p !== D().body; p = p.parentElement) {
        if (/(auto|scroll|hidden)/.test(cs(p).overflowX) && p.getBoundingClientRect().right <= cw + 1) return; // inside a scroller
      }
      wide.push(el);
    });
    wide.slice(0, 10).forEach((el) => out.push(mk('reflow', sev, 'An element reaches past the edge of the page',
      'within ' + cw + ' px', el, 'right edge at ' + Math.round(el.getBoundingClientRect().right) + ' px')));
    all.forEach((el) => {
      if (!shown(el)) return;
      const s = cs(el);
      if (/(hidden|clip)/.test(s.overflowX) && el.scrollWidth > el.clientWidth + 1 && el.clientWidth > 0) {
        out.push(mk('reflow', 'S', 'Text is clipped by its box', 'all content visible or scrollable', el,
          'scrollWidth ' + el.scrollWidth + ' > clientWidth ' + el.clientWidth));
      }
    });
    return { probe: 'reflow', checked: all.length, findings: out };
  };

  const FOCUSABLE = 'a[href],button,input:not([type=hidden]),select,textarea,summary,[tabindex]';
  const tabbables = () => [...D().querySelectorAll(FOCUSABLE)].filter((e) => !e.disabled && e.tabIndex >= 0 && shown(e));
  const indicator = (el) => {
    const s = cs(el);
    return { outline: s.outlineStyle + ' ' + s.outlineWidth, shadow: s.boxShadow, bg: s.backgroundColor,
      border: s.borderTopColor + s.borderBottomColor, color: s.color, deco: s.textDecorationLine,
      paint: s.fill + s.stroke };
  };
  function how(before, after) {
    const o = after.outline.split(' ');
    if (o[0] !== 'none' && parseFloat(o[1]) > 0) return 'outline';
    if (after.shadow !== 'none' && after.shadow !== before.shadow) return 'shadow';
    if (after.bg !== before.bg || after.border !== before.border || after.deco !== before.deco || after.color !== before.color || after.paint !== before.paint) return 'colour';
    return '';
  }
  // Needs a real Tab key press in the frame first (JR.focusStart, then the key), so script focus
  // counts as keyboard focus; a control the page does not style must show the browser's own ring,
  // or the probe says unmeasurable instead of flagging every control.
  P.focus = function () {
    const els = tabbables(), out = [], vw = D().documentElement.clientWidth;
    els.forEach((el) => {
      if (el.tabIndex > 0) out.push(mk('focus', 'S', 'A positive tabindex changes the Tab order', 'tabindex 0 or none', el, 'tabindex=' + el.tabIndex));
    });
    const ctl = D().createElement('button');
    ctl.textContent = 'x'; ctl.style.cssText = 'position:fixed;left:0;top:0';
    D().body.appendChild(ctl);
    const cb = indicator(ctl); ctl.focus({ preventScroll: true });
    const known = D().activeElement === ctl && ctl.matches(':focus-visible') && how(cb, indicator(ctl)) !== '';
    ctl.blur(); ctl.remove();
    if (!known) {
      return { probe: 'focus', checked: els.length, findings: out,
        info: { unmeasurable: 'a plain button shows no ring under script focus: press a real Tab key in the frame, then run again' } };
    }
    let notKeyboard = 0;
    els.forEach((el) => {
      const before = indicator(el);
      el.focus({ preventScroll: true });
      if (D().activeElement !== el) { notKeyboard++; return; } // a control that refuses focus was not checked either
      if (!el.matches(':focus-visible')) { notKeyboard++; el.blur(); return; }
      const r = el.getBoundingClientRect(), h = how(before, indicator(el));
      if (r.right < 0 || r.left > vw) out.push(mk('focus', 'S', 'Focus lands on an element drawn off the page', 'inside the page when focused', el, 'left edge at ' + Math.round(r.left) + ' px'));
      if (!h) out.push(mk('focus', 'M', 'A focused control shows no indicator', 'a visible outline, shadow or colour change', el, 'outline none, no shadow, no colour change'));
      else if (h === 'colour') out.push(mk('focus', 'C', 'Focus is shown only by a colour change', 'an outline or shadow', el, 'colour or underline only', false));
      el.blur();
    });
    let prevY = -Infinity;
    els.forEach((el) => {
      const y = el.getBoundingClientRect().top + W().scrollY;
      if (y < prevY - 150) out.push(mk('focus', 'C', 'The Tab order jumps back up the page', 'DOM order matches reading order', el, 'previous stop at ' + Math.round(prevY) + ' px, this at ' + Math.round(y) + ' px', false));
      prevY = Math.max(prevY, y);
    });
    return { probe: 'focus', checked: els.length, findings: out, info: { notKeyboardFocus: notKeyboard } };
  };

  P.headings = function () {
    const hs = [...D().querySelectorAll('h1,h2,h3,h4,h5,h6,[role=heading]')];
    const lvl = (h) => (h.getAttribute('aria-level') ? +h.getAttribute('aria-level') : (/^H\d$/.test(h.tagName) ? +h.tagName[1] : 2));
    const out = [], h1 = hs.filter((h) => lvl(h) === 1);
    if (h1.length !== 1) out.push(mk('headings', 'S', 'The page does not have exactly one top-level heading', 'one h1', D().body, h1.length + ' h1 elements'));
    let prev = 0;
    hs.forEach((h) => {
      if (!snip(h) && !h.querySelector('img[alt]:not([alt=""])') && !h.getAttribute('aria-label')) {
        out.push(mk('headings', 'S', 'A heading has no text', 'text in every heading', h, 'empty h' + lvl(h)));
      }
      if (prev && lvl(h) > prev + 1) out.push(mk('headings', 'C', 'A heading level is skipped', 'h' + (prev + 1) + ' or shallower', h, 'h' + lvl(h) + ' follows h' + prev));
      prev = lvl(h);
    });
    return { probe: 'headings', checked: hs.length, findings: out, info: { outline: hs.slice(0, 60).map((h) => lvl(h) + ':' + snip(h).slice(0, 30)) } };
  };

  function accName(el) {
    const by = el.getAttribute('aria-labelledby');
    if (by) return by.split(/\s+/).map((id) => { const n = D().getElementById(id); return n ? n.textContent : ''; }).join(' ').trim();
    if (el.getAttribute('aria-label')) return el.getAttribute('aria-label').trim();
    if (el.labels && el.labels.length) return [...el.labels].map((l) => l.textContent).join(' ').trim();
    if (el.tagName === 'INPUT' && /^(button|submit|reset)$/.test(el.type)) return (el.value || '').trim();
    let t = '';
    el.childNodes.forEach(function walk(n) {
      if (n.nodeType === 3) t += n.nodeValue;
      else if (n.nodeType === 1 && n.getAttribute('aria-hidden') !== 'true') {
        if (n.tagName === 'IMG') t += n.getAttribute('alt') || '';
        else if (n.tagName.toLowerCase() === 'svg') { const ti = n.querySelector('title'); t += n.getAttribute('aria-label') || (ti ? ti.textContent : ''); }
        else n.childNodes.forEach(walk);
      }
    });
    return (t.trim() || el.getAttribute('title') || '').trim();
  }
  P.names = function () {
    const out = [];
    const ctl = [...D().querySelectorAll('a[href],button,input:not([type=hidden]),select,textarea,summary,[role=button],[role=tab],[role=switch],[role=checkbox]')].filter(shown);
    ctl.forEach((el) => { if (!accName(el)) out.push(mk('names', 'M', 'A control has no accessible name', 'text, aria-label or a label', el, 'name is empty')); });
    D().querySelectorAll('img').forEach((el) => {
      if (shown(el) && !el.hasAttribute('alt')) out.push(mk('names', 'S', 'An image has no alt attribute', 'alt text, or alt="" if decorative', el, 'no alt attribute'));
    });
    D().querySelectorAll('[role=img]').forEach((el) => {
      if (shown(el) && !accName(el)) out.push(mk('names', 'M', 'An image role has no accessible name', 'aria-label or a title', el, 'name is empty'));
    });
    return { probe: 'names', checked: ctl.length, findings: out };
  };

  // One finding per class of identical findings (the 24 cells of one warning table are one problem):
  // same probe, severity, wording, measurement and last selector segment (nth-of-type dropped).
  // `count` says how many; `element` is the first of them.
  function group(findings) {
    const by = new Map();
    findings.forEach((f) => {
      const tail = f.element.replace(/:nth-of-type\(\d+\)/g, '').split(' > ').pop();
      const k = [f.probe, f.severity, f.what, f.measured, tail].join('|');
      if (by.has(k)) by.get(k).count++; else { const g = Object.assign({}, f, { count: 1 }); delete g.href; by.set(k, g); }
    });
    return [...by.values()];
  }

  // What sweep and run returned since the last digest: the seat cannot keep a variable between its
  // browser calls, so the page keeps the results the digest is made from.
  const seen = [];
  function runProbes(names, th, max) {
    th = Object.assign({ contrast: 4.5, contrastLarge: 3, target: 24 }, th || {});
    const cap = max === undefined ? 40 : max;
    return JSON.stringify(names.map((n) => {
      if (!P[n]) throw new Error('unknown probe ' + n);
      const r = P[n](th), all = group(r.findings);
      const over = cap ? Math.max(0, all.length - cap) : 0;
      return Object.assign(r, { raw: r.findings.length, truncated: over, findings: cap ? all.slice(0, cap) : all });
    }));
  }

  const JR = {
    // Reload the report at a width in a theme, open every group with the report's own control, and
    // say what state the page is really in (the theme key is shared by the whole origin).
    async load(report, width, wantTheme) {
      const f = F(), want = wantTheme || 'light';
      f.style.width = width + 'px';
      try { localStorage.removeItem('jr-theme'); } catch (e) { /* storage blocked: the toggle below still decides */ }
      await new Promise((res) => { f.onload = res; if (f.getAttribute('src') === report) f.contentWindow.location.reload(); else f.src = report; });
      const d = D(), t = d.querySelector('.theme-toggle');
      for (let i = 0; i < 2 && theme() !== want && t; i++) t.click();
      const x = d.querySelector('[data-action="expand"]');
      if (x) x.click(); else d.querySelectorAll('details').forEach((e) => { e.open = true; });
      await wait(250);
      const st = { page: page(), view: view(), asked: width + 'px ' + want, innerWidth: W().innerWidth, themeAsked: want, themeGot: theme(),
        groupsOpen: d.querySelectorAll('details[open]').length + '/' + d.querySelectorAll('details').length, title: d.title };
      if (st.themeGot !== want) st.error = 'theme is ' + st.themeGot + ', not ' + want;
      if (st.innerWidth !== width) st.error = 'frame is ' + st.innerWidth + ' px, not ' + width;
      return st;
    },
    // Every view of one persona, the probes that need no key press. The focus probe is run by hand
    // after a real Tab (see the skill), so a persona with `keys` is swept first and keyed second.
    async sweep(report, id) {
      const p = (await (await fetch('personas.json')).json()).personas.find((x) => x.id === id);
      if (!p) throw new Error('unknown persona ' + id);
      const views = [];
      for (const v of p.views) {
        const names = (v.probes || p.probes).filter((n) => n !== 'focus');
        const state = await JR.load(report, v.width, v.theme);
        views.push(state.error ? { state } : { state, probes: JSON.parse(runProbes(names, p.thresholds, 0)) });
      }
      const out = JSON.stringify({ persona: id, views });
      seen.push({ out });
      return out;
    },
    run(names, th, max) {
      const out = runProbes(names, th, max);
      seen.push({ out, state: { view: view(), page: page() } }); // the view now, not the view at digest time
      return out;
    },
    // What the probes said they could not measure, without the findings, for everything sweep and run
    // returned since the last digest; the seat writes it to digest-<persona>.json exactly as printed.
    // It is an array, not a string, so the browser tool prints it as plain JSON.
    digest() {
      const slim = (p) => ({ probe: p.probe, checked: p.checked, raw: p.raw, truncated: p.truncated,
        info: Object.fromEntries(['skipped', 'passedUnverified', 'unmeasurable', 'notKeyboardFocus'].filter((k) => p.info && k in p.info).map((k) => [k, p.info[k]])) });
      return seen.splice(0).map(({ out, state }) => {
        const o = JSON.parse(out);
        if (o.views) return { views: o.views.map((v) => ({ state: v.state, probes: (v.probes || []).map(slim) })) };
        return { views: [{ state, probes: o.map(slim) }] };
      });
    },
    helpers: { rgba, scaled }, // pure parts, so selftest can run them under node without a browser
    media() { return mediaRules(); },
    focusStart() { W().focus(); if (D().activeElement) D().activeElement.blur(); W().scrollTo(0, 0); return D().activeElement.tagName; },
    focused() {
      const el = D().activeElement;
      if (!el || el === D().body) return { tag: 'BODY' };
      const r = el.getBoundingClientRect(), s = cs(el);
      return { view: view(), element: sel(el), text: snip(el), focusVisible: el.matches(':focus-visible'),
        outline: s.outlineStyle + ' ' + s.outlineWidth + ' ' + s.outlineColor, shadow: s.boxShadow,
        inViewport: r.bottom > 0 && r.top < W().innerHeight && r.right > 0 && r.left < W().innerWidth };
    },
    // The visible text of one part of the page, for the judgment questions; max defaults to 1500.
    text(selector, max) {
      const el = D().querySelector(selector);
      return el ? { view: view(), element: sel(el), text: el.innerText.replace(/\s+/g, ' ').trim().slice(0, max || 1500) } : null;
    },
    mark(selector) {
      const el = D().querySelector(selector);
      if (!el) return null;
      let st = D().getElementById('jr-mark');
      if (!st) { st = D().createElement('style'); st.id = 'jr-mark'; D().head.appendChild(st); }
      st.textContent = '[data-jr-mark]{outline:3px dashed #f0f !important;outline-offset:2px !important}';
      JR.unmark();
      el.setAttribute('data-jr-mark', '');
      el.scrollIntoView({ block: 'center' });
      const r = el.getBoundingClientRect();
      return { view: view(), x: Math.round(r.left), y: Math.round(r.top), w: Math.round(r.width), h: Math.round(r.height) };
    },
    unmark() { D().querySelectorAll('[data-jr-mark]').forEach((e) => e.removeAttribute('data-jr-mark')); },
  };
  window.JR = JR;
})();
