import { afterAll, describe, expect, it } from "@jest/globals";
import { execFileSync, spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import readline from "node:readline";

const MOBILE_ROOT = path.resolve(__dirname, "../../..");
const TSX_BIN = path.join(MOBILE_ROOT, "node_modules/.bin/tsx");
const SERVER_SCRIPT = path.join(MOBILE_ROOT, "scripts/fake-sync-server.ts");
const MAKE_SCHEMAS = path.resolve(MOBILE_ROOT, "../../docs/sync-design/tools/make_schemas.py");
const REAL_SCHEMAS_DIR = fs.mkdtempSync(path.join(os.tmpdir(), "reader-fake-proc-schemas-"));
execFileSync("python3", ["-I", MAKE_SCHEMAS, REAL_SCHEMAS_DIR], { stdio: "ignore" });
afterAll(() => {
  fs.rmSync(REAL_SCHEMAS_DIR, { recursive: true, force: true });
});

interface RunningFake {
  port: number;
  origin: string;
  baseUrl: string;
  stderr: () => string;
  shutdown: () => Promise<number | null>;
  kill: () => void;
}

async function startFakeServer(args: string[], env: Record<string, string> = {}): Promise<RunningFake> {
  const proc: ChildProcessWithoutNullStreams = spawn(TSX_BIN, [SERVER_SCRIPT, ...args], {
    env: { ...process.env, ...env },
    stdio: ["pipe", "pipe", "pipe"],
  });
  const stderrChunks: string[] = [];
  proc.stderr.on("data", (chunk: Uint8Array) => {
    stderrChunks.push(new TextDecoder().decode(chunk));
  });
  const rl = readline.createInterface({ input: proc.stdout });
  const firstLine = await new Promise<string>((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`fake-sync-server timed out: ${stderrChunks.join("")}`)), 10_000);
    rl.once("line", (line) => {
      clearTimeout(timer);
      resolve(line);
    });
    proc.once("exit", (code) => {
      clearTimeout(timer);
      reject(new Error(`fake-sync-server exited early (${code ?? "null"}): ${stderrChunks.join("")}`));
    });
  });
  const parsed = JSON.parse(firstLine) as { port: number };
  const origin = `http://127.0.0.1:${parsed.port}`;
  return {
    port: parsed.port,
    origin,
    baseUrl: `${origin}/v1/reader`,
    stderr: () => stderrChunks.join(""),
    shutdown: async () => {
      await fetch(`${origin}/_admin/shutdown`, { method: "POST" });
      return new Promise<number | null>((resolve) => {
        if (proc.exitCode !== null) {
          resolve(proc.exitCode);
          return;
        }
        proc.once("exit", (code) => resolve(code));
      });
    },
    kill: () => {
      if (proc.exitCode === null) proc.kill("SIGTERM");
    },
  };
}

describe("fake-sync-server.ts HTTP process", () => {
  it("prints {port}, seeds books via --seed, injects faults via /_admin, and validates cleanly", async () => {
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "fake-sync-test-"));
    const pdfPath = path.join(tmpDir, "SampleSeed.pdf");
    const pdfBytes = new TextEncoder().encode("%PDF-1.4\n% seed fixture\n%%EOF\n");
    fs.writeFileSync(pdfPath, pdfBytes);
    const pdfSha = createHash("sha256").update(pdfBytes).digest("hex");

    const srv = await startFakeServer(["--seed", pdfPath], { FAKE_VALIDATE: "1" });
    try {
      expect(srv.port).toBeGreaterThan(0);

      // Pair a Mac over loopback so we can query /v1/books and /v1/blobs.
      const tokResp = await fetch(`${srv.baseUrl}/v1/pairing/tokens`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ kind: "mac" }),
      });
      expect(tokResp.status).toBe(200);
      const { token } = (await tokResp.json()) as { token: string };
      const redeemResp = await fetch(`${srv.baseUrl}/v1/pairing/redeem`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ token, deviceId: "mac-seed-test", name: "Mac", platform: "macos", appVersion: "1.0" }),
      });
      expect(redeemResp.status).toBe(200);
      const { credential } = (await redeemResp.json()) as { credential: string };

      const booksResp = await fetch(`${srv.baseUrl}/v1/books`, {
        headers: { authorization: `Bearer ${credential}` },
      });
      expect(booksResp.status).toBe(200);
      const booksBody = (await booksResp.json()) as { books: { bookId: string; sha256: string; hasBlob: boolean }[] };
      expect(booksBody.books).toHaveLength(1);
      expect(booksBody.books[0]?.sha256).toBe(pdfSha);
      expect(booksBody.books[0]?.hasBlob).toBe(true);

      const blobResp = await fetch(`${srv.baseUrl}/v1/blobs/${pdfSha}`, {
        headers: { authorization: `Bearer ${credential}` },
      });
      expect(blobResp.status).toBe(200);
      expect(new Uint8Array(await blobResp.arrayBuffer())).toEqual(pdfBytes);

      // Inject httpError fault and reset.
      await fetch(`${srv.origin}/_admin/faults`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ httpError: { status: 503, code: "server_busy", message: "down for test" } }),
      });
      const errResp = await fetch(`${srv.baseUrl}/v1/health`);
      expect(errResp.status).toBe(503);
      await fetch(`${srv.origin}/_admin/reset`, { method: "POST" });
      const okResp = await fetch(`${srv.baseUrl}/v1/health`);
      expect(okResp.status).toBe(200);

      const exitCode = await srv.shutdown();
      expect(exitCode).toBe(0);
      expect(srv.stderr()).toBe("");
    } finally {
      srv.kill();
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  it("fails loudly (HTTP 500 + stderr + non-zero exit) when FAKE_VALIDATE=1 detects a schema mismatch", async () => {
    const tmpSchemas = fs.mkdtempSync(path.join(os.tmpdir(), "fake-sync-bad-schema-"));
    for (const file of fs.readdirSync(REAL_SCHEMAS_DIR)) {
      fs.copyFileSync(path.join(REAL_SCHEMAS_DIR, file), path.join(tmpSchemas, file));
    }
    // Mutate envelope.schema.json so server responses fail schema validation.
    const envSchemaPath = path.join(tmpSchemas, "envelope.schema.json");
    const envSchema = JSON.parse(fs.readFileSync(envSchemaPath, "utf8")) as { required: string[] };
    envSchema.required.push("impossibleFieldForValidationTest");
    fs.writeFileSync(envSchemaPath, JSON.stringify(envSchema, null, 2));

    const srv = await startFakeServer(["--schemas-dir", tmpSchemas], { FAKE_VALIDATE: "1" });
    try {
      const tok = (await (
        await fetch(`${srv.baseUrl}/v1/pairing/tokens`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ kind: "mac" }),
        })
      ).json()) as { token: string };
      const { credential } = (await (
        await fetch(`${srv.baseUrl}/v1/pairing/redeem`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ token: tok.token, deviceId: "mac-val", name: "Mac", platform: "macos", appVersion: "1.0" }),
        })
      ).json()) as { credential: string };

      // Registering a book returns a book envelope -> triggers FAKE_VALIDATE mismatch!
      const badResp = await fetch(`${srv.baseUrl}/v1/books`, {
        method: "POST",
        headers: { authorization: `Bearer ${credential}`, "content-type": "application/json" },
        body: JSON.stringify({
          sha256: "a".repeat(64),
          size: 10,
          format: "pdf",
          title: "Bad",
          filename: "bad.pdf",
        }),
      });
      expect(badResp.status).toBe(500);

      const exitCode = await srv.shutdown();
      expect(exitCode).not.toBe(0);
      expect(srv.stderr()).toContain("FAKE_VALIDATE FAIL");
    } finally {
      srv.kill();
      fs.rmSync(tmpSchemas, { recursive: true, force: true });
    }
  });
});
