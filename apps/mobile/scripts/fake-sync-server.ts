#!/usr/bin/env -S npx tsx
/**
 * Loopback-only HTTP wrapper around `MockSyncServer` implementing the TailDrive rev 3.2
 * `/v1/reader` API for cross-client tests (Mac Swift `ReaderSync` + Phone TypeScript `SyncEngine`).
 *
 * Usage:
 *   npx tsx apps/mobile/scripts/fake-sync-server.ts [--port 0] [--server-id srv_fake] \
 *     [--validate] [--seed /path/to/book.pdf ...] [--seed-manifest /path/to/manifest.json]
 *
 * Environment:
 *   FAKE_VALIDATE=1        Validate every non-admin response against `docs/sync-design/spec/schemas/`
 *                          and fail loudly (HTTP 500 + stderr + non-zero exit on shutdown).
 *   FAKE_SYNC_PORT=0       TCP port on 127.0.0.1 (0 = random ephemeral port).
 *   FAKE_SERVER_ID=...     Server identifier reported in health/redeem/pull responses.
 *   FAKE_SEED_BOOKS=...    Comma- or colon-separated paths to PDF/EPUB files to seed on startup.
 *   FAKE_SCHEMAS_DIR=...   Override path to generated JSON schemas directory.
 *
 * Stdout:
 *   First line is always `{"port": N}` once listening on 127.0.0.1.
 *
 * Loopback-only admin endpoints (bypass fault injection):
 *   GET  /_admin/state     Inspect server stats, active faults, and validation failure count.
 *   POST /_admin/faults    Set `{ diskFull?, fullCode?, offline?, httpError?, loseResponses? }`.
 *   POST /_admin/reset     Clear all injected faults.
 *   POST /_admin/seed      Seed a book `{ path }` or `{ sha256, bytesBase64, title, filename, format, docId? }`.
 *   POST /_admin/shutdown  Gracefully shut down (exits 1 if FAKE_VALIDATE recorded any mismatch).
 */

import { Buffer } from "node:buffer";
import { createHash } from "node:crypto";
import fs from "node:fs";
import http, { type IncomingMessage, type ServerResponse } from "node:http";
import type { AddressInfo } from "node:net";
import path from "node:path";
import { SpecSchemaValidator } from "../src/sync/mock/schemaValidator";
import { MockSyncServer } from "../src/sync/mock/server";

const BIND_HOST = "127.0.0.1" as const;

interface HttpErrorFault {
  status: number;
  code?: string;
  message?: string;
  paths?: string[];
}

interface CliConfig {
  port: number;
  serverId: string;
  validate: boolean;
  schemasDir: string;
  seedPaths: string[];
  seedManifests: string[];
  seedPlatform: string | null;
  seedTier: string | null;
  skipBroken: boolean;
}

function defaultSchemasDir(): string {
  return path.resolve(__dirname, "../../../docs/sync-design/spec/schemas");
}

function parseArgs(argv: string[]): CliConfig {
  let port = Number(process.env.FAKE_SYNC_PORT ?? "0");
  let serverId = process.env.FAKE_SERVER_ID ?? "srv_fake";
  let validate = process.env.FAKE_VALIDATE === "1" || process.env.FAKE_VALIDATE === "true";
  let schemasDir = process.env.FAKE_SCHEMAS_DIR ?? defaultSchemasDir();
  const seedPaths: string[] = [];
  const seedManifests: string[] = [];
  let seedPlatform: string | null = process.env.FAKE_SEED_PLATFORM ?? null;
  let seedTier: string | null = process.env.FAKE_SEED_TIER ?? null;
  let skipBroken = process.env.FAKE_SKIP_BROKEN === "1" || process.env.FAKE_SKIP_BROKEN === "true";

  if (process.env.FAKE_SEED_BOOKS) {
    for (const entry of process.env.FAKE_SEED_BOOKS.split(/[,:\n]/)) {
      const trimmed = entry.trim();
      if (trimmed) seedPaths.push(trimmed);
    }
  }

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--port" && i + 1 < argv.length) {
      port = Number(argv[++i]);
    } else if (arg === "--server-id" && i + 1 < argv.length) {
      serverId = argv[++i];
    } else if (arg === "--validate") {
      validate = true;
    } else if (arg === "--schemas-dir" && i + 1 < argv.length) {
      schemasDir = argv[++i];
    } else if (arg === "--seed" && i + 1 < argv.length) {
      seedPaths.push(argv[++i]);
    } else if (arg === "--seed-manifest" && i + 1 < argv.length) {
      seedManifests.push(argv[++i]);
    } else if (arg === "--seed-platform" && i + 1 < argv.length) {
      seedPlatform = argv[++i];
    } else if (arg === "--seed-tier" && i + 1 < argv.length) {
      seedTier = argv[++i];
    } else if (arg === "--skip-broken") {
      skipBroken = true;
    } else if (arg === "--help" || arg === "-h") {
      process.stderr.write(
        "Usage: fake-sync-server.ts [--port N] [--server-id ID] [--validate] [--seed FILE ...] [--seed-manifest MANIFEST] [--seed-platform phone|mac] [--seed-tier S|M|L] [--skip-broken]\n",
      );
      process.exit(0);
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }

  if (!Number.isInteger(port) || port < 0 || port > 65535) {
    throw new Error(`Invalid port: ${port}`);
  }
  return { port, serverId, validate, schemasDir, seedPaths, seedManifests, seedPlatform, seedTier, skipBroken };
}

function isLoopbackAddress(address: string | undefined): boolean {
  return address === "127.0.0.1" || address === "::1" || address === "::ffff:127.0.0.1";
}

function inferFormat(filePath: string): "pdf" | "epub" {
  const ext = path.extname(filePath).toLowerCase();
  if (ext === ".epub") return "epub";
  return "pdf";
}

function seedFileInto(mock: MockSyncServer, filePath: string, overrides?: { format?: string; title?: string; docId?: string }): string {
  const resolved = path.resolve(filePath);
  const buffer = fs.readFileSync(resolved);
  const bytes = new Uint8Array(buffer.buffer, buffer.byteOffset, buffer.byteLength);
  const sha256 = createHash("sha256").update(bytes).digest("hex");
  const filename = path.basename(resolved);
  const format = overrides?.format ?? inferFormat(resolved);
  const title = overrides?.title ?? path.basename(resolved, path.extname(resolved));
  const result = mock.seedBook({
    sha256,
    bytes,
    title,
    filename,
    format,
    docId: overrides?.docId,
  });
  return result.bookId;
}

function seedManifestInto(
  mock: MockSyncServer,
  manifestPath: string,
  filter?: { platform?: string | null; tier?: string | null; skipBroken?: boolean },
): void {
  const resolved = path.resolve(manifestPath);
  const dir = path.dirname(resolved);
  const raw = JSON.parse(fs.readFileSync(resolved, "utf8")) as unknown;
  const entries = Array.isArray(raw)
    ? raw
    : typeof raw === "object" && raw !== null && Array.isArray((raw as { books?: unknown }).books)
      ? (raw as { books: unknown[] }).books
      : [];
  for (const item of entries) {
    if (typeof item !== "object" || item === null) continue;
    const entry = item as {
      file?: unknown;
      format?: unknown;
      id?: unknown;
      title?: unknown;
      platforms?: unknown;
      tier?: unknown;
      expect?: { opens?: unknown };
    };
    if (typeof entry.file !== "string") continue;
    if (filter?.platform) {
      if (!Array.isArray(entry.platforms) || !entry.platforms.includes(filter.platform)) continue;
    }
    if (filter?.tier && entry.tier !== filter.tier) continue;
    if (filter?.skipBroken && entry.expect && entry.expect.opens === false) continue;
    const format = entry.format === "pdf" || entry.format === "epub" ? entry.format : inferFormat(entry.file);
    if (format !== "pdf" && format !== "epub") continue;
    const full = path.resolve(dir, entry.file);
    if (!fs.existsSync(full)) continue;
    const title = typeof entry.title === "string" ? entry.title : typeof entry.id === "string" ? entry.id : undefined;
    seedFileInto(mock, full, { format, title });
  }
}

async function readBody(req: IncomingMessage): Promise<Buffer> {
  const chunks: Buffer[] = [];
  for await (const chunk of req) {
    chunks.push(typeof chunk === "string" ? Buffer.from(chunk) : (chunk as Buffer));
  }
  return Buffer.concat(chunks);
}

function writeJson(res: ServerResponse, status: number, body: unknown): void {
  const payload = Buffer.from(JSON.stringify(body), "utf8");
  res.writeHead(status, {
    "content-type": "application/json",
    "content-length": String(payload.byteLength),
  });
  res.end(payload);
}

function stripReaderPrefix(pathname: string): string {
  const prefix = "/v1/reader";
  if (pathname === prefix) return "/";
  if (pathname.startsWith(`${prefix}/`)) return pathname.slice(prefix.length);
  return pathname;
}

async function main(): Promise<void> {
  const config = parseArgs(process.argv.slice(2));
  const validator = config.validate ? new SpecSchemaValidator(config.schemasDir) : null;
  const mock = new MockSyncServer({
    serverId: config.serverId,
    now: () => new Date().toISOString(),
    rejectHighlightNoteId: false,
  });

  for (const manifest of config.seedManifests) {
    seedManifestInto(mock, manifest, {
      platform: config.seedPlatform,
      tier: config.seedTier,
      skipBroken: config.skipBroken,
    });
  }
  for (const filePath of config.seedPaths) {
    seedFileInto(mock, filePath);
  }

  let httpErrorFault: HttpErrorFault | null = null;
  let validationFailures = 0;
  let shuttingDown = false;

  const shutdown = (reason: string): void => {
    if (shuttingDown) return;
    shuttingDown = true;
    server.close(() => {
      if (validationFailures > 0) {
        process.stderr.write(
          `[fake-sync-server] exiting non-zero (${validationFailures} schema validation failure(s), reason=${reason})\n`,
        );
        process.exit(1);
      }
      process.exit(0);
    });
    // Close any keep-alive sockets so shutdown finishes immediately.
    if (typeof server.closeAllConnections === "function") {
      server.closeAllConnections();
    }
  };

  const handleAdmin = async (req: IncomingMessage, res: ServerResponse, url: URL): Promise<void> => {
    if (!isLoopbackAddress(req.socket.remoteAddress)) {
      writeJson(res, 403, { error: { code: "forbidden", message: "admin endpoints are loopback-only" } });
      return;
    }

    const method = req.method ?? "GET";
    const pathname = url.pathname;

    if (method === "GET" && pathname === "/_admin/state") {
      const recordSummaries = mock.recordSummaries();
      const recordCountsByKind: Record<string, number> = {};
      for (const rec of recordSummaries) {
        if (!rec.deleted) {
          recordCountsByKind[rec.kind] = (recordCountsByKind[rec.kind] ?? 0) + 1;
        }
      }
      writeJson(res, 200, {
        ...mock.stats(),
        baseUrl: mock.baseUrl ?? null,
        offline: mock.offline,
        diskFull: mock.diskFull,
        fullCode: mock.fullCode,
        loseResponses: mock.loseResponses,
        httpError: httpErrorFault,
        validate: config.validate,
        validationFailures,
        recordCountsByKind,
        recordSummaries,
      });
      return;
    }

    if (method === "POST" && pathname === "/_admin/faults") {
      const raw = await readBody(req);
      let body: Record<string, unknown>;
      try {
        body = raw.byteLength > 0 ? (JSON.parse(raw.toString("utf8")) as Record<string, unknown>) : {};
      } catch {
        writeJson(res, 400, { error: { code: "bad_request", message: "invalid JSON" } });
        return;
      }
      if (typeof body.diskFull === "boolean") mock.diskFull = body.diskFull;
      if (body.fullCode === "disk_full" || body.fullCode === "quota_exceeded") mock.fullCode = body.fullCode;
      if (typeof body.offline === "boolean") mock.offline = body.offline;
      if (typeof body.loseResponses === "number" && Number.isInteger(body.loseResponses) && body.loseResponses >= 0) {
        mock.loseResponses = body.loseResponses;
      }
      if ("httpError" in body) {
        if (body.httpError === null) {
          httpErrorFault = null;
        } else if (typeof body.httpError === "object" && body.httpError !== null) {
          const err = body.httpError as Record<string, unknown>;
          if (typeof err.status === "number" && Number.isInteger(err.status) && err.status >= 400 && err.status <= 599) {
            httpErrorFault = {
              status: err.status,
              code: typeof err.code === "string" ? err.code : undefined,
              message: typeof err.message === "string" ? err.message : undefined,
              paths: Array.isArray(err.paths) ? err.paths.filter((p): p is string => typeof p === "string") : undefined,
            };
          } else {
            writeJson(res, 400, { error: { code: "bad_request", message: "httpError.status must be 400..599" } });
            return;
          }
        }
      }
      writeJson(res, 200, {
        ok: true,
        offline: mock.offline,
        diskFull: mock.diskFull,
        fullCode: mock.fullCode,
        loseResponses: mock.loseResponses,
        httpError: httpErrorFault,
      });
      return;
    }

    if (method === "POST" && pathname === "/_admin/reset") {
      mock.offline = false;
      mock.diskFull = false;
      mock.fullCode = "disk_full";
      mock.loseResponses = 0;
      httpErrorFault = null;
      writeJson(res, 200, { ok: true });
      return;
    }

    if (method === "POST" && pathname === "/_admin/seed") {
      const raw = await readBody(req);
      let body: Record<string, unknown>;
      try {
        body = JSON.parse(raw.toString("utf8")) as Record<string, unknown>;
      } catch {
        writeJson(res, 400, { error: { code: "bad_request", message: "invalid JSON" } });
        return;
      }
      if (typeof body.path === "string") {
        const bookId = seedFileInto(mock, body.path, {
          format: typeof body.format === "string" ? body.format : undefined,
          title: typeof body.title === "string" ? body.title : undefined,
          docId: typeof body.docId === "string" ? body.docId : undefined,
        });
        writeJson(res, 200, { ok: true, bookId });
        return;
      }
      if (
        typeof body.sha256 === "string" &&
        typeof body.bytesBase64 === "string" &&
        typeof body.title === "string" &&
        typeof body.filename === "string" &&
        typeof body.format === "string"
      ) {
        const buf = Buffer.from(body.bytesBase64, "base64");
        const bytes = new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength);
        const result = mock.seedBook({
          sha256: body.sha256,
          bytes,
          title: body.title,
          filename: body.filename,
          format: body.format,
          docId: typeof body.docId === "string" ? body.docId : undefined,
        });
        writeJson(res, 200, { ok: true, ...result });
        return;
      }
      writeJson(res, 400, { error: { code: "bad_request", message: "expected { path } or inline book fields" } });
      return;
    }

    if (method === "POST" && pathname === "/_admin/shutdown") {
      writeJson(res, 200, { ok: true, validationFailures });
      res.once("finish", () => shutdown("admin"));
      return;
    }

    writeJson(res, 404, { error: { code: "not_found", message: `unknown admin route ${method} ${pathname}` } });
  };

  const server = http.createServer((req, res) => {
    void (async () => {
      const method = req.method ?? "GET";
      const address = server.address() as AddressInfo | null;
      const hostHeader = req.headers.host ?? `${BIND_HOST}:${address?.port ?? config.port}`;
      const url = new URL(req.url ?? "/", `http://${hostHeader}`);

      if (url.pathname.startsWith("/_admin/")) {
        await handleAdmin(req, res, url);
        return;
      }

      if (mock.offline) {
        // Drop the socket abruptly to simulate a real network outage.
        res.destroy();
        return;
      }

      if (httpErrorFault) {
        const normalized = stripReaderPrefix(url.pathname);
        const matches =
          !httpErrorFault.paths ||
          httpErrorFault.paths.length === 0 ||
          httpErrorFault.paths.some((prefix) => normalized.startsWith(prefix));
        if (matches) {
          writeJson(res, httpErrorFault.status, {
            error: {
              code: httpErrorFault.code ?? "server_busy",
              message: httpErrorFault.message ?? "injected HTTP error",
            },
          });
          return;
        }
      }

      const rawBody = method === "GET" || method === "HEAD" ? undefined : await readBody(req);
      const headers = new Headers();
      for (const [key, value] of Object.entries(req.headers)) {
        if (value === undefined) continue;
        if (Array.isArray(value)) {
          for (const item of value) headers.append(key, item);
        } else {
          headers.set(key, value);
        }
      }

      let response: Response;
      try {
        const init: RequestInit = { method, headers };
        if (rawBody && rawBody.byteLength > 0) {
          const copy = new Uint8Array(rawBody.byteLength);
          copy.set(rawBody);
          init.body = copy;
        }
        response = await mock.fetch(url.toString(), init, {
          loopback: isLoopbackAddress(req.socket.remoteAddress),
        });
      } catch (error) {
        // e.g. loseResponses simulated a dropped response after applying state.
        if (error instanceof TypeError) {
          res.destroy();
          return;
        }
        const message = error instanceof Error ? error.message : String(error);
        process.stderr.write(`[fake-sync-server] unhandled error for ${method} ${url.pathname}: ${message}\n`);
        writeJson(res, 500, { error: { code: "server_busy", message } });
        return;
      }

      const responseBytes = Buffer.from(await response.arrayBuffer());
      const contentType = response.headers.get("content-type") ?? "";

      if (validator && contentType.includes("application/json") && responseBytes.byteLength > 0) {
        let parsed: unknown;
        try {
          parsed = JSON.parse(responseBytes.toString("utf8"));
        } catch (parseErr) {
          validationFailures += 1;
          const detail = parseErr instanceof Error ? parseErr.message : String(parseErr);
          process.stderr.write(`[FAKE_VALIDATE FAIL] ${method} ${url.pathname} (${response.status}): invalid JSON: ${detail}\n`);
          writeJson(res, 500, {
            error: { code: "bad_request", message: `FAKE_VALIDATE: invalid JSON response for ${method} ${url.pathname}` },
          });
          return;
        }
        const errors = validator.validateHttpResponse(method, url.pathname, response.status, parsed);
        if (errors.length > 0) {
          validationFailures += 1;
          const summary = errors.map((e) => `${e.path}: ${e.message}`).join("; ");
          process.stderr.write(`[FAKE_VALIDATE FAIL] ${method} ${url.pathname} (${response.status}): ${summary}\n`);
          writeJson(res, 500, {
            error: {
              code: "bad_request",
              message: `FAKE_VALIDATE schema mismatch on ${method} ${url.pathname}: ${summary}`,
            },
          });
          return;
        }
      }

      const outHeaders: Record<string, string> = {};
      response.headers.forEach((value, key) => {
        outHeaders[key] = value;
      });
      if (method !== "HEAD" && !("content-length" in outHeaders)) {
        outHeaders["content-length"] = String(responseBytes.byteLength);
      }
      res.writeHead(response.status, outHeaders);
      res.end(method === "HEAD" ? undefined : responseBytes);
    })().catch((err: unknown) => {
      const message = err instanceof Error ? err.message : String(err);
      process.stderr.write(`[fake-sync-server] request handler failure: ${message}\n`);
      if (!res.headersSent) {
        writeJson(res, 500, { error: { code: "server_busy", message } });
      } else {
        res.destroy();
      }
    });
  });

  process.on("SIGINT", () => shutdown("SIGINT"));
  process.on("SIGTERM", () => shutdown("SIGTERM"));

  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(config.port, BIND_HOST, () => {
      server.removeListener("error", reject);
      resolve();
    });
  });

  const addr = server.address() as AddressInfo;
  mock.baseUrl = `http://${BIND_HOST}:${addr.port}/v1/reader`;
  // First stdout line is strictly `{"port": N}` for harness discovery.
  process.stdout.write(`${JSON.stringify({ port: addr.port })}\n`);
}

main().catch((error: unknown) => {
  const message = error instanceof Error ? error.stack ?? error.message : String(error);
  process.stderr.write(`[fake-sync-server] fatal: ${message}\n`);
  process.exit(1);
});
