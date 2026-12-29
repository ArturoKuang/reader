// Serves the redesign prototypes on this Mac and on its private Tailscale address.
// Started by the "prototypes" service in paseo.json. It never listens on other networks.
import http from "node:http";
import { readFile } from "node:fs/promises";
import { execFileSync } from "node:child_process";

const port = Number(process.env.PASEO_PORT || 4180);
const pdfjs = "../../apps/mobile/node_modules/pdfjs-dist/legacy/build/"; // the PDF library the phone app uses
const html = "text/html", css = "text/css", js = "text/javascript";
const MIME = {
  ".html": html,
  ".css": css,
  ".js": js,
  ".json": "application/json",
  ".svg": "image/svg+xml",
  ".woff2": "font/woff2",
  ".mp4": "video/mp4",
};
const files = {
  "/": ["final/stage.html", html], "/stage.js": ["final/stage.js", js], "/stage.css": ["final/stage.css", css],
  "/app": ["final/index.html", html], "/app.js": ["final/app.js", js], "/app.css": ["final/app.css", css], "/engine.js": ["final/engine.js", js], "/content3.js": ["final/content3.js", js],
  "/learn-content.js": ["final/learn-content.js", js], "/learn.js": ["final/learn.js", js], "/review.js": ["final/review.js", js], "/learn.css": ["final/learn.css", css],
  "/literata.woff2": ["final/fonts/literata.woff2", "font/woff2"], "/literata-italic.woff2": ["final/fonts/literata-italic.woff2", "font/woff2"], "/roboto.woff2": ["final/fonts/roboto.woff2", "font/woff2"],
  "/round-2/": ["line.html", html], "/line.js": ["line.js", js], "/line.css": ["line.css", css], "/content2.js": ["content2.js", js],
  "/origin.pdf": ["origin.pdf", "application/pdf"], "/pdf.mjs": [pdfjs + "pdf.min.mjs", js], "/pdf.worker.mjs": [pdfjs + "pdf.worker.min.mjs", js],
  "/style.css": ["style.css", css], "/content.js": ["content.js", js],
  "/round-1/": ["index.html", html], "/round-1/style.css": ["style.css", css], "/round-1/app.js": ["app.js", js], "/round-1/content.js": ["content.js", js],
};

function resolveBakeoff(pathname) {
  if (pathname === "/bakeoff" || pathname === "/bakeoff/") return ["bakeoff/index.html", html];
  if (pathname === "/bakeoff/videos" || pathname === "/bakeoff/videos/") return ["bakeoff/videos/index.html", html];
  const videoMatch = pathname.match(/^\/bakeoff\/videos\/([a-zA-Z0-9._-]+\.(mp4|html|css|js))$/i);
  if (videoMatch && !videoMatch[1].includes("..")) {
    const ext = "." + videoMatch[2].toLowerCase();
    return [`bakeoff/videos/${videoMatch[1]}`, MIME[ext]];
  }
  const exact = {
    "/bakeoff/opus": ["bakeoff/opus/stage.html", html],
    "/bakeoff/opus/": ["bakeoff/opus/stage.html", html],
    "/bakeoff/opus/app": ["bakeoff/opus/index.html", html],
    "/bakeoff/astra": ["bakeoff/astra/stage.html", html],
    "/bakeoff/astra/": ["bakeoff/astra/stage.html", html],
    "/bakeoff/astra/app": ["bakeoff/astra/index.html", html],
  };
  if (exact[pathname]) return exact[pathname];
  const m = pathname.match(/^\/bakeoff\/(opus|astra)\/([a-zA-Z0-9._\/-]+)$/);
  if (!m) return null;
  const rel = m[2];
  if (rel.includes("..") || rel.startsWith("/") || rel.includes("//")) return null;
  const extMatch = rel.match(/\.[a-z0-9]+$/i);
  const mime = extMatch ? MIME[extMatch[0].toLowerCase()] : null;
  if (!mime) return null;
  return [`bakeoff/${m[1]}/${rel}`, mime];
}

function listen(host) {
  const server = http.createServer(async (req, res) => {
    const pathname = req.url.split("?")[0];
    const hit = files[pathname] || resolveBakeoff(pathname);
    res.setHeader("Cache-Control", "no-store");
    if (!hit || !["GET", "HEAD"].includes(req.method)) return res.writeHead(404).end();
    try {
      const body = await readFile(new URL(hit[0], import.meta.url));
      const contentType = hit[1].startsWith("text/") || hit[1] === "application/json" ? `${hit[1]}; charset=utf-8` : hit[1];
      if (hit[1] === "video/mp4") {
        const total = body.length;
        const range = req.headers.range;
        if (range) {
          const m = range.match(/^bytes=(\d*)-(\d*)$/);
          if (!m || (m[1] === "" && m[2] === "")) {
            res.writeHead(416, { "Content-Range": `bytes */${total}`, "Accept-Ranges": "bytes" }).end();
            return;
          }
          let start, end;
          if (m[1] === "") {
            const suffix = Number(m[2]);
            start = Math.max(0, total - suffix);
            end = total - 1;
          } else {
            start = Number(m[1]);
            end = m[2] === "" ? total - 1 : Math.min(Number(m[2]), total - 1);
          }
          if (!Number.isFinite(start) || !Number.isFinite(end) || start >= total || start > end || start < 0) {
            res.writeHead(416, { "Content-Range": `bytes */${total}`, "Accept-Ranges": "bytes" }).end();
            return;
          }
          res.writeHead(206, {
            "Content-Type": contentType,
            "Content-Range": `bytes ${start}-${end}/${total}`,
            "Content-Length": end - start + 1,
            "Accept-Ranges": "bytes",
          }).end(req.method === "HEAD" ? undefined : body.subarray(start, end + 1));
          return;
        }
        res.writeHead(200, {
          "Content-Type": contentType,
          "Content-Length": total,
          "Accept-Ranges": "bytes",
        }).end(req.method === "HEAD" ? undefined : body);
        return;
      }
      res.writeHead(200, { "Content-Type": contentType }).end(req.method === "HEAD" ? undefined : body);
    } catch { res.writeHead(500).end(); }
  });
  server.on("error", (e) => { console.error(`Can't listen on ${host}:${port} (${e.code})`); if (host === "127.0.0.1") process.exit(1); });
  server.listen(port, host, () => console.log(`Prototypes at http://${host}:${port}/`));
}

listen("127.0.0.1");
try {
  const ip = execFileSync("tailscale", ["ip", "-4"], { encoding: "utf8", timeout: 3000 }).trim();
  const [a, b] = ip.split(".").map(Number);
  if (a === 100 && b >= 64 && b <= 127) listen(ip); // Tailscale's private range only
} catch { console.warn("Tailscale isn't available, so this is reachable on this Mac only."); }
