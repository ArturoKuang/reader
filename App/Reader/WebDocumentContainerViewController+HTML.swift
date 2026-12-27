import ReaderCore
import WebKit

extension WebDocumentContainerViewController {
    func loadHTML(generation: Int, readerScript: String) {
        guard let webView else { return }
        acceptSpineReports = false
        let source = String(decoding: session.bookData, as: UTF8.self)
        let script = Self.prepareHTML + "(\(WebHTMLBuilder.javaScriptString(source)));\n" + readerScript
        let scripts = webView.configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        if isViewVisibleOnScreen {
            healthMonitor.scheduleLoadTimeout(generation: generation, delay: 6, allowProgressGrace: true)
        }
        webView.loadHTMLString(HTMLDocument.shell, baseURL: LocalAssetSchemeHandler.url(for: session.bookURL))
    }

    /// Index after stylesheets load so hidden elements are excluded from the book text.
    func indexHTML(in webView: WKWebView) {
        let generation = healthMonitor.loadGeneration
        webView.evaluateJavaScript("JSON.stringify(window.readerHTMLIndex())") { [weak self, weak webView] value, _ in
            guard let self, let webView, self.webView === webView, generation == self.healthMonitor.loadGeneration else { return }
            if let json = value as? String,
               let index = try? JSONDecoder().decode(HTMLDocument.self, from: Data(json.utf8)), !index.sections.isEmpty {
                self.session.applyHTMLIndex(index)
            } else {
                self.session.notice = "Couldn't read this HTML document."
            }
            self.finishDocumentLoad(webView)
        }
    }

    /// WebKit parses the file as inert markup, never as the web view's top-level page.
    /// Keep author fragment IDs intact and use separate, delimiter-safe section anchors.
    private static let prepareHTML = #"""
    (source => {
      const template = document.createElement("template");
      template.innerHTML = source;
      const root = template.content;
      const article = document.getElementById("reader-html-article");
      const title = root.querySelector("title")?.textContent.trim() || "";
      document.title = title;
      root.querySelectorAll("script, base, meta, title, iframe, frame, object, embed, template, noscript").forEach(el => el.remove());
      root.querySelectorAll("form").forEach(form => form.replaceWith(...form.childNodes));
      root.querySelectorAll("input, textarea, select, button").forEach(control => control.disabled = true);
      for (const el of root.querySelectorAll("*")) {
        for (const name of el.getAttributeNames()) {
          if (/^(on|data-tts-|data-annotation-|data-anchor$|data-index$|ping$|autofocus$|contenteditable$)/i.test(name)) el.removeAttribute(name);
        }
        if (/^(reader-|spine-)/.test(el.id)) el.removeAttribute("id");
        if (el.localName === "style") document.head.append(el);
        if (el.localName === "link") {
          if (el.rel?.toLowerCase() === "stylesheet") document.head.append(el);
          else el.remove();
        }
      }

      // Extract up to the next heading, including any partial outer containers.
      // This handles headings nested inside <main>, <article> and other wrappers.
      const headings = [...root.querySelectorAll("h1,h2,h3,h4,h5,h6")].filter(h =>
        h.textContent.trim() && !h.closest("[hidden], [aria-hidden=true], nav, table, details"));
      const sections = [];
      function add(content, heading) {
        const section = document.createElement("section");
        section.dataset.ttsSection = sections.length;
        section.dataset.anchor = "reader-html-" + sections.length;
        section.append(content);
        article.append(section);
        sections.push({ section, heading });
      }
      function before(heading) {
        const range = document.createRange();
        range.setStart(root, 0);
        range.setEndBefore(heading);
        return range.extractContents();
      }
      if (headings.length) {
        const intro = before(headings[0]);
        if (intro.textContent.trim() || intro.querySelector("img, svg, hr")) add(intro, null);
      }
      headings.forEach((heading, i) => add(headings[i+1] ? before(headings[i+1]) : root, heading));
      if (!headings.length) add(root, null);
      window.readerHTMLIndex = () => ({
        title, sections: sections.map(({section, heading}) => ({
          heading: heading?.innerText.trim() || "", level: heading ? Number(heading.localName[1]) : 0,
          text: section.innerText.trim()
        }))
      });
    })
    """#
}

extension ReaderSession {
    func articleAnchor(at index: Int) -> MarkdownAnchor? {
        guard index >= 0, index < pageCount else { return nil }
        if bookKind == .html { return .make(sectionIndex: index, anchorID: "reader-html-\(index)") }
        guard let markdown, markdown.sections.indices.contains(index) else { return nil }
        return .make(sectionIndex: index, anchorID: markdown.sections[index].anchorID)
    }

    func applyHTMLIndex(_ index: HTMLDocument) {
        let text = index.bookText(fallbackTitle: bookURL.deletingPathExtension().lastPathComponent)
        bookText = text
        let env = AppEnvironment.current
        // Only WebKit can read this format, so the shelf's search uses what it found here.
        try? BookTextCache.save(text, caches: env.ensureDirectory(env.paths.caches), fingerprint: fingerprint, fs: env.fs)
        pageCount = text.pages.count
        page = min(page, pageCount)
        sectionTitle = text.pages[page - 1].section ?? text.title
        outline = index.sections.enumerated().compactMap { offset, section in
            guard !section.heading.isEmpty, let anchor = articleAnchor(at: offset) else { return nil }
            return OutlineRow(id: anchor.anchorID, title: section.heading, page: nil,
                              cfi: anchor.rawValue, depth: max(section.level - 1, 0))
        }
        onPageChange?()
        prepareBookText()
    }
}
