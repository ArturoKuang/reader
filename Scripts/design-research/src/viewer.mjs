// Exercise the shipped Markdown, EPUB and PDF viewers with the real PassageHelp decision code.
// The host records requests locally, with no provider, sync or personal files.
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { chromium, webkit } from 'playwright';
import assert from 'node:assert/strict';
export const root = path.resolve(process.env.READER_REPO);
const src = path.resolve(root, 'apps/mobile/src');
const esbuild = createRequire(src + '/reader/help.ts')('esbuild');
export const quotes = [
  'With each throw it lands a little farther away.',
  'mountain',
  'The Moon is falling too. It just keeps missing the Earth.',
  'The secret is in the shape of the ground.',
  'The stone continues to fall, and the ground continues to get out of its way.',
  'Imagine throwing a stone from the top of a mountain.',
];
export async function code(inputs = {}) {
  const variants = { ...inputs };
  const plugins = [
    {
      name: 'local-candidate',
      setup(build) {
        build.onLoad({ filter: /[.]ts$/ }, (args) => {
          const relative = path.relative(src, args.path);
          if (variants[relative]) return { contents: variants[relative], loader: 'ts' };
        });
      },
    },
  ];
  if (variants['viewer/styles.ts'] || variants['viewer/help.ts'] || variants['viewer/card.ts']) {
    const fresh = await esbuild.build({
      plugins,
      entryPoints: [src + '/viewer/index.ts'],
      bundle: true,
      write: false,
      minify: true,
      format: 'iife',
      globalName: 'ReaderHelp',
      target: ['chrome100', 'safari16'],
      charset: 'utf8',
      legalComments: 'none',
    });
    const content = fresh.outputFiles[0].text.trim();
    assert(!content.toLowerCase().includes('</script'));
    variants['reader/helpViewer.generated.ts'] =
      'export const HELP_VIEWER_SCRIPT = ' + JSON.stringify(content) + ';';
  }
  const wrapper = await esbuild.build({
    plugins,
    stdin: {
      contents:
        'export {markdownViewerHtml,pdfViewerHtml,epubViewerHtml} from "./reader/viewerHtml";export {renderMarkdownArticle,parseMarkdown} from "./markdown";',
      resolveDir: src,
    },
    bundle: true,
    write: false,
    platform: 'node',
    format: 'cjs',
  });
  const mod = { exports: {} };
  new Function('module', 'exports', 'require', wrapper.outputFiles[0].text)(
    mod,
    mod.exports,
    createRequire(src + '/reader/help.ts'),
  );
  const ex = mod.exports;
  const page = ex.markdownViewerHtml();
  const gravity = fs.readFileSync(root + '/apps/mobile/assets/samples/gravity.md', 'utf8');
  const article = ex.renderMarkdownArticle(ex.parseMarkdown(gravity, 'gravity.md'));
  const host = await esbuild.build({
    plugins,
    stdin: {
      contents:
        'export {PassageHelp} from "./reader/help";export {SHARED_HIGHLIGHT_PALETTE} from "./contract/tokens.generated";',
      resolveDir: src,
    },
    bundle: true,
    write: false,
    platform: 'browser',
    globalName: 'Bench',
    format: 'iife',
  });
  return {
    md: page,
    article,
    pdf: ex.pdfViewerHtml(),
    epub: ex.epubViewerHtml(),
    host: host.outputFiles[0].text,
  };
}
export function launch(engine) {
  if (engine === 'webkit')
    return webkit.launch({ headless: true, executablePath: process.env.READER_WEBKIT || undefined });
  assert.equal(engine, 'chromium');
  return chromium.launch({ headless: true, chromiumSandbox: true });
}
const vendor = path.resolve(root, 'apps/mobile/assets/vendor');
const corpus = path.resolve(root, 'apps/mobile/assets/samples');
const messages = {
  pdf: {
    type: 'open-pdf',
    base64: fs.readFileSync(corpus + '/ishmael-pdf.pdf', 'base64'),
    workerSource: fs.readFileSync(vendor + '/pdfjs/pdf.worker.min.mjs.bin', 'utf8'),
    page: 1,
  },
  epub: { type: 'open-epub', base64: fs.readFileSync(corpus + '/ishmael-epub.epub', 'base64') },
};
export async function open(browser, app, spec) {
  const { format } = spec;
  const book =
    format === 'md'
      ? { type: 'open-markdown', title: 'A Field Guide to Gravity', html: app.article }
      : messages[format];
  assert(book);
  const { width, height, theme, quote, os, scale = 1, earlier = false, reduced = true } = spec;
  const context = await browser.newContext({
    viewport: { width, height },
    deviceScaleFactor: 1,
    hasTouch: true,
    isMobile: true,
    userAgent:
      os === 'android'
        ? 'Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 Chrome/130 Mobile Safari/537.36'
        : 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148',
    reducedMotion: reduced ? 'reduce' : 'no-preference',
    serviceWorkers: 'block',
  });
  try {
    const p = await context.newPage();
    p.setDefaultTimeout(5500);
    const stop = setTimeout(() => context.close().catch(() => {}), 18000);
    stop.unref();
    context.on('close', () => clearTimeout(stop));
    const errors = [];
    p.on('pageerror', (e) => errors.push(String(e)));
    await context.routeWebSocket(/.*/, (socket) => socket.close());
    await context.route(/^https?:/, async (r) => {
      const url = new URL(r.request().url());
      if (url.origin !== 'https://reader.test') {
        errors.push('Blocked an external request');
        return r.abort();
      }
      if (url.pathname === '/index.html')
        return r.fulfill({
          headers: {
            'Content-Security-Policy':
              "default-src 'self' 'unsafe-inline' 'unsafe-eval' blob: data:; connect-src 'self' blob: data:; frame-src 'self' blob: data:; worker-src 'self' blob:",
          },
          contentType: 'text/html; charset=utf-8',
          body: app[format],
        });
      const file = path.resolve(vendor, url.pathname.slice(1) + '.bin');
      if (file.startsWith(vendor + '/') && fs.existsSync(file))
        return r.fulfill({ contentType: 'application/javascript', path: file });
      errors.push('No local asset ' + url.pathname);
      return r.abort();
    });
    if (process.env.READER_DEBUG) {
      p.on('console', (m) => console.log('console', m.type(), m.text().slice(0, 130)));
      p.on('requestfailed', (r) => console.log('network', r.url().slice(0, 80), r.failure()?.errorText));
      p.on('pageerror', (e) => console.log('error', String(e).slice(0, 180)));
    }
    await p.goto('https://reader.test/index.html', { waitUntil: 'load' });
    if (errors.length) throw new Error(errors.join());
    await p.waitForFunction(() => typeof __hostMessage === 'function');
    await p.addScriptTag({ content: app.host });
    await p.evaluate(
      async ({ theme, os, scale, book, earlier, sourceTitle }) => {
        const state = (window.state = {
          events: [],
          notes: [],
          words: [],
          highlights: [],
          requests: [],
          errors: [],
        });
        const host = (window.host = new Bench.PassageHelp());
        const send = (window.send = (m) => window.__hostMessage(JSON.stringify(m)));
        const names = 'Yellow Green Blue Pink Purple Orange'.split(' ');
        const ignore = () => {};
        host.connect({
          book: book.type === 'open-markdown' ? 'gravity' : 'ishmael',
          colors: Bench.SHARED_HIGHLIGHT_PALETTE.map((x) => ({ ...x, name: names[x.id - 1] })),
          show: (view, saved) => send({ type: 'help', view, saved }),
          saved: () => ({}),
          hasTutor: async () => false,
          related: async () =>
            earlier
              ? [
                  {
                    reason: '“a stone”',
                    score: 1,
                    note: {
                      id: 'test',
                      mark: 'test',
                      book: 'other',
                      bookTitle: sourceTitle || 'Motion',
                      path: 'Motion.md',
                      quote: 'a stone',
                      body:
                        typeof earlier === 'string' ? earlier : 'Falling can look like moving sideways.',
                      updated: '',
                    },
                  },
                ]
              : [],
          dictionary: async () => ({ meaning: 'A high point of land.' }),
          keptWord: () => null,
          ask: async (...args) => {
            state.requests.push(args[0]);
            throw Error('No live providers');
          },
          keepNote: (passage, saved, question, words) => {
            state.notes.push({ passage, question, words });
            return 'note1';
          },
          highlight: (passage, saved, color) => state.highlights.push({ passage, color }),
          keepWord: (passage, term, gloss) => state.words.push({ passage, term, gloss }),
          keptUnfinished: ignore,
          opened: ignore,
          closed: ignore,
          glow: ignore,
          hush: ignore,
          connected: async () => [],
          speak: ignore,
        });
        window.ReactNativeWebView = {
          postMessage: (raw) => {
            const m = JSON.parse(raw);
            if (m.type === 'corpus') state.slices = m.slices;
            if (m.type === 'location') state.location = m;
            if (m.type === 'error') state.errors.push(m.message);
            if (m.type === 'selection') {
              state.selection = m;
              host.select(m);
            }
            if (m.type === 'help-action') {
              state.events.push(m.act);
              host.act(m.id, m.act, m.value);
            }
            if (m.type === 'help-draft') host.draft(m.id, m.question, m.words);
          },
        };
        const [top, bottom, start] =
          os === 'android' ? [30, 16, 54] : os === 'ipad' ? [24, 20, 62] : [54, 34, 44];
        window.safe = { top, bottom };
        await send({ type: 'set-room', top, bottom, start });
        await send({
          type: 'set-appearance',
          appearance: { theme, fontScale: scale, margins: 'normal' },
        });
        await send(book);
        if (state.errors.length) throw new Error(state.errors.join());
        await document.fonts.ready;
      },
      { os, theme, scale, book, earlier, sourceTitle: spec.sourceTitle },
    );
    if (format === 'md')
      await p.waitForFunction(() =>
        document.querySelector('#reader-md-article')?.textContent.includes('sideways'),
      );
    else await p.waitForFunction(() => state.slices?.some((s) => s.text.includes('Ishmael')));
    await p.evaluate(() => Promise.all([...document.images].map((im) => im.decode().catch(() => {}))));
    await p.evaluate(
      async ({ q, position }) => {
        if (position == null) await window.send({ type: 'select-quote', quote: q });
        else {
          const section = sections.find((s) => s.text.includes(q));
          const flow = flowOf(section);
          const at = section.text.indexOf(q);
          const start = flow.fromPlain(at),
            end = flow.fromPlain(at + q.length, true);
          const rs = flow.lines(start, end);
          const top = rs[0].top,
            bottom = rs[rs.length - 1].bottom;
          const free = visualViewport.height - safe.bottom - safe.top - bottom + top;
          window.scrollBy(0, top - safe.top - Math.max(0, free) * position);
          await new Promise(requestAnimationFrame);
          window.before = { y: scrollY, x: scrollX, pageY: visualViewport.pageTop };
          help.select({ flow, start, end });
        }
        if (window.state.errors.length) throw Error(window.state.errors.join());
      },
      { q: quote, position: spec.position },
    );
    await p.locator('.bub button.more').waitFor();
    await settle(p);
    assert.deepEqual(errors, []);
    const selected = await p.evaluate(() => state.selection);
    assert.equal(selected.quote, quote);
    if (format !== 'pdf') assert(selected.cfi, JSON.stringify(selected).slice(0, 270));
    if (format === 'pdf') assert(selected.page > 0, JSON.stringify(selected).slice(0, 270));
    return { p, errors, context, selected };
  } catch (e) {
    await context.close();
    throw e;
  }
}
export async function settle(p) {
  await p.evaluate(async () => {
    const start = performance.now();
    let last = '',
      stable = 0;
    const root = document.querySelector('reader-help').shadowRoot;
    while (stable < 4) {
      await new Promise(requestAnimationFrame);
      const parts = [
        ...root.querySelectorAll('.bub,.menu,.card,.card>.in,.actions,.sel,.write textarea'),
      ];
      const signature = [
        scrollX,
        scrollY,
        visualViewport.pageTop,
        visualViewport.pageLeft,
        innerWidth,
        innerHeight,
        document.documentElement.scrollHeight,
        ...parts.flatMap((e) => {
          const { x, y, width, height } = e.getBoundingClientRect();
          return [x, y, width, height];
        }),
      ].join('/');
      stable =
        signature === last &&
        !parts.some((e) =>
          e
            .getAnimations()
            .some((a) => a.playState === 'running' && Number.isFinite(a.effect.getTiming().iterations)),
        )
          ? stable + 1
          : 0;
      last = signature;
      if (performance.now() - start > 3500) throw Error('Could not settle ' + signature.slice(0, 90));
    }
  });
}
export function inspect() {
  const r = document.querySelector('reader-help').shadowRoot;
  const shape = (e) => {
    const { x, y, width, height } = e.getBoundingClientRect();
    return { x, y, width, height };
  };
  const b = r.querySelector('.bub') || r.querySelector('.card:not(.strip)');
  const anchor = [...r.querySelectorAll('.sel')].map(shape);
  if (!b) return { anchor, off: true, scrollY };
  const box = shape(b);
  const width = visualViewport?.width || document.documentElement.clientWidth;
  const height = visualViewport?.height || document.documentElement.clientHeight;
  const view = {
    x: visualViewport?.offsetLeft || 0,
    y: safe.top + (visualViewport?.offsetTop || 0),
    width,
    height: height - safe.bottom - safe.top,
  };
  const common = (a, c) =>
    Math.max(0, Math.min(a.x + a.width, c.x + c.width) - Math.max(a.x, c.x)) *
    Math.max(0, Math.min(a.y + a.height, c.y + c.height) - Math.max(a.y, c.y));
  const buttons = [...b.querySelectorAll('button')]
    .filter((e) => e.getClientRects().length)
    .map((e) => {
      const rect = shape(e),
        center = r.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2);
      return {
        ...rect,
        label: e.getAttribute('aria-label') || e.textContent,
        act: e.dataset.act || '',
        reachable: e.contains(center),
        overflow: e.scrollWidth > e.clientWidth + 1,
      };
    });
  const overlaps = anchor.reduce((sum, q) => sum + common(view, q), 0);
  return {
    anchor,
    box,
    buttons,
    scrollY,
    scrollX,
    before: window.before,
    pageY: visualViewport.pageTop,
    pageX: visualViewport.pageLeft,
    view,
    innerWidth,
    innerHeight,
    clientWidth: document.documentElement.clientWidth,
    root: shape(document.querySelector('reader-help')),
    scrollWidth: document.documentElement.scrollWidth,
    visible: common(view, box) / (box.width * box.height),
    covered: overlaps ? anchor.reduce((sum, q) => sum + common(box, q), 0) / overlaps : 0,
    area: (box.width * box.height) / (width * height),
    selected: overlaps,
    beside: b.classList.contains('beside'),
  };
}
export async function exercise(p, task) {
  const targets = [];
  const tap = async (selector) => {
    const el = p.locator(selector).first();
    const info = await el.evaluate((e) => {
      const r = e.getBoundingClientRect(),
        v = visualViewport,
        x = r.x + r.width / 2,
        y = r.y + r.height / 2;
      return {
        x,
        y,
        w: r.width,
        h: r.height,
        hit: e.contains(e.getRootNode().elementFromPoint(x, y)),
        safe:
          r.y >= v.offsetTop + safe.top - 1 &&
          r.bottom <= v.offsetTop + v.height - safe.bottom + 1 &&
          r.x >= v.offsetLeft - 1 &&
          r.right <= v.offsetLeft + v.width + 1,
      };
    });
    if (
      selector === '.bub .more' ||
      selector === '.bub [data-act=write]' ||
      selector === '.bub [data-act=start]'
    ) {
      if (!info.hit || !info.safe)
        throw Error('Offer target outside safe area ' + selector + ' ' + JSON.stringify(info));
    }
    targets.push({ selector, ...info });
    await el.tap();
    await settle(p);
  };
  let clicks = 0;
  if (task === 'highlight' || (task === 'note' && !(await p.locator('.bub [data-act=write]').count()))) {
    await tap('.bub .more');
    clicks++;
    assert.equal(await p.locator('.dots button').count(), 6);
    if (task === 'highlight') {
      await tap('[aria-label="Highlight purple"]');
      clicks++;
    } else {
      await tap('.menu [role=menuitem]:text("Write a note")');
      clicks++;
    }
  } else if (task === 'note') {
    await tap('.bub [data-act=write]');
    clicks++;
  } else if (task === 'word') {
    await tap('.bub [data-act=start]');
    clicks++;
    await tap('.card [data-act=keep-word]');
    clicks++;
  } else if (task === 'explain') {
    await tap('.bub [data-act=start]');
    clicks++;
    await tap('.card [data-act=write]');
    clicks++;
  }
  if (task !== 'highlight' && task !== 'word') {
    await p.locator('.write textarea').fill('The narrator wants a change of scene.');
    await settle(p);
    await tap('[data-act=keep]');
    clicks++;
  }
  const result = await p.evaluate(() => ({
    saved: [...state.notes, ...state.words, ...state.highlights][0]?.passage,
    selected: state.selection,
    requests: state.requests,
    notes: state.notes,
    words: state.words,
    highlights: state.highlights,
    errors: state.errors,
    events: state.events,
    quote: state.selection.quote,
    open: host.open,
    scrollY,
    pageY: visualViewport.pageTop,
    pageX: visualViewport.pageLeft,
  }));
  assert.deepEqual(result.errors, []);
  assert.deepEqual(result.requests, []);
  assert(!result.open);
  if (task === 'highlight') {
    assert.equal(result.highlights.length, 1);
    assert.equal(result.highlights[0].color, 5);
    assert.equal(result.highlights[0].passage.quote, result.quote);
  } else if (task === 'word') {
    assert.equal(result.words.length, 1);
    assert.equal(result.words[0].passage.quote, result.quote);
    assert(result.words[0].gloss.meaning);
  } else {
    assert.equal(result.notes.length, 1);
    assert.equal(result.notes[0].words, 'The narrator wants a change of scene.');
    assert.equal(result.notes[0].passage.quote, result.quote);
  }
  assert.equal(
    result.saved.cfi ?? result.saved.page,
    result.selected.cfi ?? result.selected.page,
    'Saved location differs from selection',
  );
  return {
    clicks,
    scrollY: result.scrollY,
    pageY: result.pageY,
    pageX: result.pageX,
    targets,
    events: result.events,
  };
}

// Computed sRGB contrast excludes anti-aliasing. An OS-level accessibility audit remains separate.
export function visual() {
  const r = document.querySelector('reader-help').shadowRoot;
  const b = r.querySelector('.bub'),
    mine = b.querySelector('.mine'),
    acts = b.querySelector('.actions');
  const scale = (rgb) =>
    rgb
      .match(/[.\d]+/g)
      .slice(0, 3)
      .map(Number)
      .map((v) => v / 255)
      .map((v) => (v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4)));
  const light = (c) => {
    const [r, g, b] = scale(c);
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
  };
  const ratio = (a, b) => (Math.max(light(a), light(b)) + 0.05) / (Math.min(light(a), light(b)) + 0.05);
  const background = (e) => {
    for (; e; e = e.parentElement) {
      const bg = getComputedStyle(e).backgroundColor;
      if (!bg.endsWith(', 0)') && bg !== 'transparent') return bg;
    }
    return 'rgb(255,255,255)';
  };
  const ink = (e) => ratio(getComputedStyle(e).color, background(e));
  const primary = b.querySelector('.primary'),
    note = b.querySelector('[data-act=write]'),
    more = b.querySelector('.more');
  const text = [primary, note, mine, mine?.querySelector('small')].filter(Boolean);
  const r1 = primary.getBoundingClientRect(),
    r2 = more.getBoundingClientRect(),
    rn = note?.getBoundingClientRect();
  const padding = getComputedStyle(primary).paddingLeft;
  const preview = mine?.querySelector('span'),
    source = mine?.querySelector('small');
  const mr = mine?.getBoundingClientRect(),
    src = source?.getBoundingClientRect();
  // A clamped paragraph can lose the end of every line without losing
  // height. Include nowrap ellipses as well as vertical line clamping.
  const shortened = (element) =>
    !!element &&
    (element.scrollWidth > element.clientWidth || element.scrollHeight > element.clientHeight);
  return {
    kind: host.view().size,
    primary: primary.textContent,
    direct: !!note,
    noteText: note?.innerText,
    contrast: Math.min(...text.map(ink)),
    icon: ink(more),
    wrap: acts.offsetHeight > 55,
    sourceCut: !!(src && src.bottom > mr.bottom + 0.25),
    sourceHeight: src?.height || 0,
    metadata: mine?.querySelector('small')?.innerText?.length ?? 0,
    preview: preview?.offsetHeight || 0,
    previewWidth: preview?.getBoundingClientRect().width ?? 0,
    sourceWidth: src?.width ?? 0,
    previewShortened: shortened(preview),
    sourceShortened: shortened(source),
    previewWhole: !mine || mine.scrollHeight <= mine.clientHeight + 1,
    actions: acts.offsetHeight,
    pad: parseFloat(padding),
    noteW: rn?.width,
    leftGap: rn ? rn.left - r1.right : r2.left - r1.right,
    rightGap: rn ? r2.left - rn.right : 0,
  };
}
