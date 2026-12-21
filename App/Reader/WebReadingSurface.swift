import Foundation

/// The writing stays in the native editor. Only its measured space belongs to
/// the page. The text indexed by search, speech and sync stays unchanged.
enum WebReadingSurface {
    static let style = #"""
    body:has(> :is(#reader-md-article, #reader-html-article)) {
      --reader-chapter: #a33f26;
      font-size: calc(18px * var(--font-scale, 1));
      padding-top: 28px;
    }
    body[data-theme="original"]:has(> :is(#reader-md-article, #reader-html-article)) {
      --bg: #fcfbf8; --fg: #252b29; --fg-muted: #555f59; --accent: #235e59;
    }
    body[data-theme="night"]:has(> :is(#reader-md-article, #reader-html-article)) { --reader-chapter: #f5a68d; --accent: #93d4c6; }
    @media (prefers-color-scheme: dark) {
      body[data-theme="original"]:has(> :is(#reader-md-article, #reader-html-article)) {
        --bg: #1b2026; --fg: #eef2ef; --fg-muted: #aebbb9; --accent: #93d4c6;
        --reader-chapter: #f5a68d;
      }
    }
    :is(#reader-md-article, #reader-html-article) > section > p { margin-block: .82em; }
    #reader-md-article .reader-frontispiece { margin: 0 auto 1.1em; text-align:center; }
    #reader-md-article .reader-frontispiece img { display: block; margin-inline: auto; max-height: 24vh; object-fit: contain; }
    #reader-md-article .reader-chapter-label {
      text-align: center; color: var(--reader-chapter); text-transform: uppercase;
      letter-spacing: .2em; font: 600 .64em/1.5 -apple-system, sans-serif; margin: .7em 0;
    }
    .reader-chapter-label em { font-style: normal; }
    #reader-md-article h1.reader-opening {
      text-align: center; font-size: 2.1em; font-weight: 400; line-height: 1.15;
      letter-spacing: -.03em; margin: .2em 0 .8em;
    }
    #reader-md-article .reader-initial {
      font-size: 3.05em; float: left; line-height: .94; padding: .04em .09em 0 0;
      color: var(--reader-chapter);
    }
    """#

    static let script = #"""
    (() => {
      const article = document.querySelector('#reader-md-article, #reader-html-article');
      if (!article) return;
      window.readerChapterOpenings = () => {
        for (const title of article.querySelectorAll('#reader-md-article > section > h1')) {
          const previous = title.previousElementSibling || title.parentElement.previousElementSibling?.lastElementChild;
          if (!previous?.matches('p') || !/^chapter\s+([ivxlcdm]+|\d+)$/i.test(previous.textContent.trim())) continue;
          title.classList.add('reader-opening');
          previous.classList.add('reader-chapter-label');
          // WebKit's ::first-letter can drop the first selected character later
          // in this text node. Isolate the original grapheme with no added text.
          const text = title.nextElementSibling?.firstChild;
          if (text?.parentElement.matches('p') && text.nodeType === 3 && /^\p{L}/u.test(text.data)) {
            const initial = document.createElement('span');
            initial.className = 'reader-initial';
            const first = new Intl.Segmenter(undefined, {granularity:'grapheme'}).segment(text.data).containing(0);
            text.splitText(first.segment.length);
            text.before(initial);
            initial.appendChild(text);
          }
          const art = previous.previousElementSibling;
          if (art?.matches('p') && art.querySelector(':scope > img:only-child') && !art.textContent.trim()) {
            art.classList.add('reader-frontispiece');
          }
        }
      };
      window.readerChapterOpenings();
      let active = null, gap = null;
      // Report logical section fractions even if the card is taller than the passage.
      window.readerNoteOffset = (y, section) => {
        if (!gap || gap.block.parentElement !== section) return [y, 0];
        const top = gap.block.getBoundingClientRect().bottom + window.scrollY - gap.height;
        return [y - Math.min(gap.height, Math.max(0, y - top)), gap.height];
      };
      function reserve(block, height) {
        if (!gap && !height || gap?.block === block && gap.height === height) return;
        const target = gap?.block || block;
        const edge = target.getBoundingClientRect().bottom;
        const delta = height - (gap?.height || 0);
        if (gap) gap.block.style.removeProperty("padding-bottom");
        gap = height ? {block, height} : null;
        if (gap) block.style.paddingBottom = height + 'px';
        if (edge <= 0 && target.isConnected) window.scrollBy(0, delta);
        window.__readerInvalidateSectionMetrics?.();
        window.readerLayoutMarginNotes?.();
        if (!delta || edge <= 0 || matchMedia('(prefers-reduced-motion: reduce)').matches ||
            document.body.classList.contains('reader-tts-open')) return;
        const timing = delta > 0 ? {duration:310, easing:'cubic-bezier(.22,.75,.2,1)'}
                                 : {duration:210, easing:'cubic-bezier(.36,0,.5,1)'};
        function shift(from) {
          for (let node = from?.nextElementSibling; node; node = node.nextElementSibling) {
            if (node.getBoundingClientRect().top > innerHeight + Math.abs(delta)) break;
            node.animate([{transform:'translateY(' + (-delta) + 'px)'}, {transform:'translateY(0)'}], timing);
          }
        }
        shift(target);
        shift(target.parentElement);
      }
      function paragraph(nodes, rect) {
        const block = nodes[0]?.closest('p');
        if (!block || !block.isConnected || !rect || block.parentElement?.parentElement !== article ||
            !block.parentElement.matches('section') || nodes.some(part => !block.contains(part)) ||
            getComputedStyle(article).columnCount === '2') return null;
        const edge = block.getBoundingClientRect().bottom - (gap?.block === block ? gap.height : 0);
        const distance = edge - (rect.y + rect.height);
        if (distance < -1 || distance > 66) return null;
        // The card points to the line that actually ends the passage.
        const last = [...nodes[nodes.length - 1].getClientRects()].at(-1);
        if (last && last.width > 0 && last.bottom <= innerHeight && last.bottom > 0) {
          rect.x = last.left;
          rect.width = last.width;
        }
        rect.height += Math.max(0, distance);
        return block;
      }
      window.readerPositionCard = (id, nodes, rect) => {
        const block = paragraph(nodes, rect);
        if (active?.id !== id || !rect) return;
        active.block = block;
        reserve(block, block ? active.height : 0);
      };
      window.readerNoteSpace = (id, height) => {
        if (active?.id !== id || !Number.isFinite(height)) return;
        active.height = Math.min(600, Math.max(0, height));
        if (active.block) reserve(active.block, active.height);
      };
      window.readerBeginCard = id => {
        reserve(null, 0);
        active = id ? {id, height:0, block:null} : null;
      };
    })();
    """#
}
