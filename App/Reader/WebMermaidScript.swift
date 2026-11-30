import Foundation
import ReaderCore

/// Turns the `figure.md-mermaid` source blocks `MarkdownHTMLRenderer` writes into diagrams.
///
/// The bundled Mermaid loads only when an article has a diagram. Each SVG lives in a shadow root,
/// so find, highlights, selection offsets, and Read Aloud see exactly the text they saw before:
/// the hidden source block. Controls carry their labels in CSS, not DOM text, for the same reason.
/// Diagrams re-render when the theme, font, or zoom changes, and fall back to the source with
/// a short notice when Mermaid rejects them.
enum WebMermaidScript {
    static var source: String {
        let url = WebHTMLBuilder.javaScriptString(MarkdownHTMLRenderer.mermaidScriptURL)
        return """
        (function () {
          const SCRIPT_URL = \(url);
          const SHADOW_CSS = ":host { display: block; } svg { display: block; margin: 0 auto; height: auto; } @media print { svg { max-width: 100% !important; } }";
          // Diagram text may not restyle the page or loosen Mermaid's sandbox.
          const SECURE = ["secure", "securityLevel", "startOnLoad", "maxTextSize", "maxEdges", "suppressErrorRendering", "theme", "themeVariables", "themeCSS", "darkMode", "fontFamily", "htmlLabels"];
          const MIN_FIT = 0.75;
          let loader = null, running = null, again = false, counter = 0;

          const figures = () => [...document.querySelectorAll("#reader-md-article figure.md-mermaid")];
          const sourceOf = figure => figure.querySelector(":scope > .md-mermaid-source");

          function loadMermaid() {
            if (window.mermaid) return Promise.resolve(window.mermaid);
            if (!loader) {
              loader = new Promise((resolve, reject) => {
                const script = document.createElement("script");
                script.src = SCRIPT_URL;
                script.onload = () => window.mermaid ? resolve(window.mermaid) : reject(new Error("The diagram renderer did not start."));
                script.onerror = () => reject(new Error("The diagram renderer is missing from Reader."));
                document.head.appendChild(script);
              }).catch(error => { loader = null; throw error; });
            }
            return loader;
          }

          function hex(style, name, fallback) {
            const value = style.getPropertyValue(name).trim();
            return /^#[0-9a-f]{6}$/i.test(value) ? value : fallback;
          }

          // Colors come from the page's own theme variables, so every theme, and Original in
          // dark mode, gets diagrams that match its text and surfaces.
          function config() {
            const style = getComputedStyle(document.body);
            const bg = hex(style, "--bg", "#ffffff"), fg = hex(style, "--fg", "#1c1c1e"), muted = hex(style, "--fg-muted", "#636366");
            const surface = hex(style, "--surface", "#f5f5f7"), raised = hex(style, "--surface-elev", "#efeff2");
            const rgb = parseInt(bg.slice(1), 16);
            const darkMode = (0.299 * (rgb >> 16 & 255) + 0.587 * (rgb >> 8 & 255) + 0.114 * (rgb & 255)) < 128;
            const fontFamily = style.fontFamily, fontSize = style.fontSize;
            return {
              startOnLoad: false, securityLevel: "strict", suppressErrorRendering: true, secure: SECURE,
              theme: "base", darkMode, fontFamily,
              themeVariables: {
                darkMode, fontFamily, fontSize, background: bg, textColor: fg, titleColor: fg, lineColor: muted,
                primaryColor: raised, primaryTextColor: fg, primaryBorderColor: muted,
                secondaryColor: surface, secondaryTextColor: fg, secondaryBorderColor: muted,
                tertiaryColor: surface, tertiaryTextColor: fg, tertiaryBorderColor: muted,
                mainBkg: raised, nodeBorder: muted, nodeTextColor: fg, clusterBkg: surface, clusterBorder: muted, edgeLabelBackground: bg,
                noteBkgColor: surface, noteTextColor: fg, noteBorderColor: muted,
                actorBkg: raised, actorBorder: muted, actorTextColor: fg, actorLineColor: muted, signalColor: fg, signalTextColor: fg,
                labelBoxBkgColor: raised, labelBoxBorderColor: muted, labelTextColor: fg, loopTextColor: fg,
                activationBkgColor: surface, activationBorderColor: muted, sequenceNumberColor: bg
              }
            };
          }

          // A diagram above the viewport that changes height would shove the text being read.
          function keepReadingPosition(figure, before) {
            if (before.bottom > 0) return;
            const delta = figure.getBoundingClientRect().height - before.height;
            if (!delta) return;
            window.__readerTTSProgrammaticUntil = Math.max(window.__readerTTSProgrammaticUntil || 0, performance.now() + 120);
            window.scrollBy(0, delta);
          }

          function setSourceShown(figure, shown) {
            figure.classList.toggle("is-source-shown", shown);
            const source = sourceOf(figure);
            if (source) source.hidden = figure.dataset.mermaid === "rendered" && !shown;
            const toggle = figure.querySelector(":scope > .md-mermaid-tools > button");
            if (toggle) {
              toggle.setAttribute("aria-pressed", String(shown));
              toggle.setAttribute("aria-label", shown ? "Hide diagram source" : "Show diagram source");
            }
          }

          function tools(figure) {
            let bar = figure.querySelector(":scope > .md-mermaid-tools");
            if (bar) return bar;
            bar = document.createElement("div");
            bar.className = "md-mermaid-tools";
            bar.dataset.ttsExclude = "true";
            const toggle = document.createElement("button");
            toggle.type = "button";
            toggle.className = "md-mermaid-toggle";
            toggle.addEventListener("click", () => setSourceShown(figure, !figure.classList.contains("is-source-shown")));
            bar.appendChild(toggle);
            figure.insertBefore(bar, figure.firstChild);
            return bar;
          }

          function showDiagram(figure, svg) {
            const before = figure.getBoundingClientRect();
            let host = figure.querySelector(":scope > .md-mermaid-diagram");
            if (!host) {
              host = document.createElement("div");
              host.className = "md-mermaid-diagram";
              host.setAttribute("role", "img");
              host.setAttribute("aria-label", "Diagram");
              host.attachShadow({ mode: "open" });
              figure.insertBefore(host, sourceOf(figure));
            }
            host.shadowRoot.innerHTML = "<style>" + SHADOW_CSS + "</style>" + svg;
            const graphic = host.shadowRoot.querySelector("svg");
            const box = graphic && graphic.viewBox && graphic.viewBox.baseVal;
            // Natural size, shrinking to fit the column down to MIN_FIT; wider diagrams scroll
            // sideways instead of shrinking past legibility.
            if (box && box.width > 0) {
              const width = Math.ceil(box.width);
              graphic.setAttribute("width", String(width));
              graphic.removeAttribute("height");
              graphic.style.maxWidth = "max(100%, " + Math.ceil(width * MIN_FIT) + "px)";
            }
            const notice = figure.querySelector(":scope > .md-mermaid-error");
            if (notice) notice.remove();
            figure.dataset.mermaid = "rendered";
            tools(figure);
            setSourceShown(figure, figure.classList.contains("is-source-shown"));
            keepReadingPosition(figure, before);
          }

          function showError(figure, error) {
            const before = figure.getBoundingClientRect();
            for (const stale of figure.querySelectorAll(":scope > .md-mermaid-diagram, :scope > .md-mermaid-tools")) stale.remove();
            figure.dataset.mermaid = "error";
            figure.classList.remove("is-source-shown");
            const source = sourceOf(figure);
            if (source) source.hidden = false;
            let notice = figure.querySelector(":scope > .md-mermaid-error");
            if (!notice) {
              notice = document.createElement("div");
              notice.className = "md-mermaid-error";
              notice.setAttribute("role", "note");
              figure.insertBefore(notice, source);
            }
            const first = String((error && error.message) || error || "").split("\\n").map(line => line.trim()).find(Boolean)?.replace(/:$/, "") || "Mermaid could not read it.";
            const message = first.length > 160 ? first.slice(0, 159) + "…" : first;
            notice.dataset.message = message;
            notice.setAttribute("aria-label", "Diagram could not be rendered: " + message);
            keepReadingPosition(figure, before);
          }

          // Mermaid measures in a scratch node on <body>; a failed render can leave it behind.
          function removeScratch(id) {
            for (const name of [id, "d" + id]) {
              const node = document.getElementById(name);
              if (node && !node.closest("#reader-md-article")) node.remove();
            }
          }

          async function renderPass() {
            const settings = config();
            const key = JSON.stringify(settings);
            const pending = figures().filter(figure => figure.__readerMermaidKey !== key);
            if (!pending.length) return;
            let mermaid;
            try {
              mermaid = await loadMermaid();
            } catch (error) {
              pending.forEach(figure => { showError(figure, error); figure.__readerMermaidKey = key; });
              return;
            }
            mermaid.initialize(settings);
            for (const figure of pending) {
              if (!figure.isConnected) continue;
              const code = figure.querySelector(":scope > .md-mermaid-source > code");
              // Uppercase never appears in a heading slug, so the id cannot collide with the article.
              const id = "ReaderMermaid" + (++counter);
              try {
                const result = await mermaid.render(id, code ? code.textContent : "");
                if (figure.isConnected) showDiagram(figure, result.svg);
              } catch (error) {
                if (figure.isConnected) showError(figure, error);
              } finally {
                removeScratch(id);
              }
              figure.__readerMermaidKey = key;
            }
            document.dispatchEvent(new CustomEvent("reader-mermaid-rendered"));
          }

          // Renders every diagram not yet drawn for the current look. Calls during a pass coalesce
          // into one more pass, since Mermaid renders one diagram at a time.
          window.readerMermaidRender = function () {
            if (running) { again = true; return running; }
            if (!document.querySelector("#reader-md-article figure.md-mermaid")) return Promise.resolve();
            running = (async () => {
              do { again = false; await renderPass(); } while (again);
              running = null;
            })();
            return running;
          };

          // Keeps drawn diagrams across a live reload when their source did not change, so the
          // page height, and with it the scroll position, holds still.
          window.readerMermaidCapture = function () {
            const kept = new Map();
            for (const figure of figures()) {
              if (figure.dataset.mermaid !== "rendered") continue;
              const code = figure.querySelector(":scope > .md-mermaid-source > code");
              const text = code ? code.textContent : "";
              if (!kept.has(text)) kept.set(text, figure);
            }
            return kept;
          };
          window.readerMermaidRestore = function (kept) {
            for (const figure of figures()) {
              const code = figure.querySelector(":scope > .md-mermaid-source > code");
              const text = code ? code.textContent : "";
              const old = kept.get(text);
              if (!old) continue;
              kept.delete(text);
              figure.replaceWith(old);
            }
          };

          if (window.matchMedia) {
            window.matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => window.readerMermaidRender());
          }
        })();
        """
    }
}
