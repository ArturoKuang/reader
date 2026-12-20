import { beforeEach, describe, expect, it } from "@jest/globals";
import { bookFilename, prepareBook } from "./addBook";
import { sha256Hex } from "../sync/blobs";
import { FakeClock } from "../sync/clock";
import { MemoryCredentialStore } from "../sync/credentials";
import { SyncEngine } from "../sync/engine";
import { MockSyncServer } from "../../test-support/sync-mock/server";
import { MemorySyncStorage } from "../sync/storage";
import { HttpTransport } from "../sync/transport";

const BASE = "http://sync.test/v1/reader";
const PDF = new TextEncoder().encode("%PDF-1.4\ntrailer << /ID [<C0FFEE01><00>] >>\n%%EOF\n");
const PDF_EDITED = new TextEncoder().encode("%PDF-1.4\n% edited\ntrailer << /ID [<C0FFEE01><01>] >>\n%%EOF\n");

function qr(token: string, serverId: string): string {
  return `readersync://pair?v=2&url=${encodeURIComponent(BASE)}&token=${token}&server=${serverId}`;
}

function harness() {
  const server = new MockSyncServer({ serverId: "srv_a", now: () => "2026-12-05T00:00:00.000Z" });
  const session = { baseUrl: null as string | null, credential: null as string | null };
  const requests: string[] = [];
  /** PUTs answered with 409 upload_offset_mismatch before reaching the server (another uploader's lock). */
  const lock = { conflicts: 0 };
  const transport = new HttpTransport({
    fetchImpl: (input, init) => {
      const url = new URL(String(input));
      const method = init?.method ?? "GET";
      requests.push(`${method} ${url.pathname.replace("/v1/reader", "")}`);
      if (method === "PUT" && lock.conflicts > 0) {
        lock.conflicts -= 1;
        return Promise.resolve(
          new Response(JSON.stringify({ error: { code: "upload_offset_mismatch", message: "another upload of this blob is in progress" } }), {
            status: 409,
            headers: { "content-type": "application/json", "upload-offset": "0" },
          }),
        );
      }
      return server.fetch(input, init);
    },
    baseUrl: () => session.baseUrl,
    credential: () => session.credential,
  });
  const files = new Map<string, Uint8Array>();
  const storage = new MemorySyncStorage();
  const credentials = new MemoryCredentialStore();
  const clock = new FakeClock();
  const make = () =>
    new SyncEngine({
      transport,
      storage,
      credentials,
      clock,
      session,
      device: { deviceId: "phone-1", name: "Pixel", platform: "android", appVersion: "0.0.0" },
      readBookFile: async (book) => files.get(book.sha256) ?? null,
    });
  return { server, session, requests, lock, files, storage, clock, make, engine: make() };
}

type Env = ReturnType<typeof harness>;

async function pair(env: Env): Promise<void> {
  env.server.issueToken("tok");
  await env.engine.pair(qr("tok", env.server.serverId));
}

async function add(env: Env, bytes: Uint8Array, name = "Moby Dick.pdf") {
  const prepared = await prepareBook(bytes, { uri: `file:///picked/${name}`, name });
  env.files.set(prepared.sha256, bytes);
  const result = await env.engine.importBook(prepared);
  return { prepared, ...result };
}

function serverBook(env: Env, sha256: string) {
  return env.server.fetch(`${BASE}/v1/books`, {
    headers: { authorization: `Bearer ${env.session.credential}` },
  }).then(async (response) => {
    const body = (await response.json()) as { books: { bookId: string; docId?: string; files: { sha256: string; hasBlob: boolean }[] }[] };
    return body.books.find((book) => book.files.some((file) => file.sha256 === sha256));
  });
}

describe("adding a book on the phone", () => {
  let env: Env;
  beforeEach(async () => {
    env = harness();
    await env.engine.start();
  });

  it("registers the file with the Mac's docId and uploads its blob", async () => {
    await pair(env);
    const { prepared, bookId, existing } = await add(env, PDF);
    expect(existing).toBe(false);
    expect(prepared.docId).toBe("c0ffee01");
    expect(prepared.title).toBe("Moby Dick");
    expect(env.engine.uploadState(bookId)).toBe("queued");
    await env.engine.flush();
    const listed = await serverBook(env, prepared.sha256);
    expect(listed?.bookId).toBe(`sha256:${prepared.sha256}`);
    expect(listed?.docId).toBe("c0ffee01");
    expect(listed?.files[0]?.hasBlob).toBe(true);
    expect(env.engine.uploadState(bookId)).toBeNull();
    expect(env.engine.listedBooks().map((book) => book.bookId)).toContain(bookId);
    expect(env.requests.filter((line) => line === "POST /v1/books")).toHaveLength(1);
    expect(env.requests.filter((line) => line.startsWith("PUT /v1/blobs/"))).toHaveLength(1);
    const put = env.requests.findIndex((line) => line.startsWith("PUT /v1/blobs/"));
    expect(put).toBeGreaterThanOrEqual(0);
    expect(put).toBeLessThan(env.requests.indexOf("POST /v1/books"));
  });

  it("resumes a half-sent upload from the server's Upload-Offset", async () => {
    await pair(env);
    const big = new Uint8Array(9 * 1024 * 1024);
    big.set(PDF, 0);
    const sha = await sha256Hex(big);
    const head = await env.server.fetch(`${BASE}/v1/blobs/${sha}`, {
      method: "PUT",
      headers: { authorization: `Bearer ${env.session.credential}`, "content-range": `bytes 0-1023/${big.length}` },
      body: big.subarray(0, 1024),
    });
    expect(head.status).toBe(202);
    env.requests.length = 0;
    const { prepared } = await add(env, big, "Big.pdf");
    await env.engine.flush();
    expect((await serverBook(env, prepared.sha256))?.files[0]?.hasBlob).toBe(true);
    const puts = env.requests.filter((line) => line.startsWith("PUT /v1/blobs/"));
    expect(puts).toHaveLength(3);
  });

  it("never registers the book before its file: while the Mac mini is full, its highlights wait too", async () => {
    await pair(env);
    env.server.diskFull = true;
    const { bookId, prepared } = await add(env, PDF);
    await env.engine.putHighlight(bookId, {
      id: "11111111-1111-4111-8111-111111111111",
      color: 1,
      quote: "call me",
      prefix: "",
      suffix: "",
      rects: [],
      extras: {},
    });
    await env.engine.flush();
    expect(env.requests).not.toContain("POST /v1/books");
    expect(await serverBook(env, prepared.sha256)).toBeUndefined();
    env.server.diskFull = false;
    await env.engine.recheckStorage();
    await env.engine.flush();
    const listed = await serverBook(env, prepared.sha256);
    expect(listed?.files[0]?.hasBlob).toBe(true);
    expect(env.server.appliedChanges.some((change) => change.bookId === bookId)).toBe(true);
  });

  it("dedupes the same file by SHA-256: no second register or upload", async () => {
    await pair(env);
    const first = await add(env, PDF);
    await env.engine.flush();
    const again = await add(env, PDF, "copy of moby.pdf");
    expect(again).toMatchObject({ bookId: first.bookId, existing: true });
    await env.engine.flush();
    expect(env.requests.filter((line) => line === "POST /v1/books")).toHaveLength(1);
    expect(env.requests.filter((line) => line.startsWith("PUT /v1/blobs/"))).toHaveLength(1);
    expect(env.engine.listedBooks().filter((book) => book.sha256 === first.prepared.sha256)).toHaveLength(1);
  });

  it("skips the PUT when HEAD says the server already has the blob", async () => {
    await pair(env);
    env.server.putBlob(await sha256Hex(PDF), PDF);
    await add(env, PDF);
    await env.engine.flush();
    expect(env.requests.some((line) => line.startsWith("HEAD /v1/blobs/"))).toBe(true);
    expect(env.requests.some((line) => line.startsWith("PUT /v1/blobs/"))).toBe(false);
  });

  it("queues offline, shows the book at once, and uploads when the network returns", async () => {
    await pair(env);
    await env.engine.refreshLibrary();
    env.server.offline = true;
    const { bookId, prepared } = await add(env, PDF);
    await env.engine.flush();
    expect(env.engine.uploadState(bookId)).toBe("queued");
    expect(env.engine.listedBooks().map((book) => book.bookId)).toContain(bookId);
    env.server.offline = false;
    await env.engine.retryNow();
    expect(env.engine.uploadState(bookId)).toBeNull();
    expect((await serverBook(env, prepared.sha256))?.files[0]?.hasBlob).toBe(true);
  });

  it("uploads on its own once the Mac mini is back, even when a pull succeeds first", async () => {
    await pair(env);
    env.server.offline = true;
    const { bookId, prepared } = await add(env, PDF);
    await env.clock.advance(0);
    expect(env.engine.uploadState(bookId)).toBe("queued");
    env.server.offline = false;
    await env.engine.pull();
    await env.clock.advance(0);
    expect(env.engine.uploadState(bookId)).toBeNull();
    expect((await serverBook(env, prepared.sha256))?.files[0]?.hasBlob).toBe(true);
  });

  it("survives an app kill: the persisted queue uploads after restart", async () => {
    const { bookId, prepared } = await add(env, PDF);
    env.engine.stop();
    const restarted = env.make();
    await restarted.start();
    expect(restarted.uploadState(bookId)).toBe("queued");
    env.server.issueToken("tok2");
    await restarted.pair(qr("tok2", env.server.serverId));
    await restarted.flush();
    expect(restarted.uploadState(bookId)).toBeNull();
    expect((await serverBook(env, prepared.sha256))?.files[0]?.hasBlob).toBe(true);
    expect(env.requests.filter((line) => line === "POST /v1/books")).toHaveLength(1);
  });

  it("on a 409 re-HEADs once and resumes from the server's offset", async () => {
    await pair(env);
    env.lock.conflicts = 1;
    const { bookId, prepared } = await add(env, PDF);
    env.requests.length = 0;
    await env.engine.flush();
    const blobCalls = env.requests.filter((line) => line.includes("/v1/blobs/")).map((line) => line.split(" ")[0]);
    expect(blobCalls).toEqual(["HEAD", "PUT", "HEAD", "PUT"]);
    expect(env.engine.uploadState(bookId)).toBeNull();
    expect((await serverBook(env, prepared.sha256))?.files[0]?.hasBlob).toBe(true);
  });

  it("stops on a second 409 (lock still held) and leaves the book queued, not failed, for the next sync", async () => {
    await pair(env);
    env.lock.conflicts = 1_000;
    const { bookId, prepared } = await add(env, PDF);
    env.requests.length = 0;
    await env.engine.flush();
    const blobCalls = env.requests.filter((line) => line.includes("/v1/blobs/")).map((line) => line.split(" ")[0]);
    expect(blobCalls).toEqual(["HEAD", "PUT", "HEAD", "PUT"]);
    expect(env.requests).not.toContain("POST /v1/books");
    expect(env.engine.uploadState(bookId)).toBe("queued");
    expect(env.engine.status().state).not.toBe("error");
    env.lock.conflicts = 0;
    await env.engine.pull();
    await env.clock.advance(0);
    expect(env.engine.uploadState(bookId)).toBeNull();
    expect((await serverBook(env, prepared.sha256))?.files[0]?.hasBlob).toBe(true);
    expect(env.requests.filter((line) => line === "POST /v1/books")).toHaveLength(1);
  });

  it("marks a missing local file as failed, and Retry uploads once it is back", async () => {
    await pair(env);
    const { bookId, prepared } = await add(env, PDF);
    env.files.delete(prepared.sha256);
    await env.engine.flush();
    expect(env.engine.uploadState(bookId)).toBe("failed");
    env.files.set(prepared.sha256, PDF);
    await env.engine.retryNow();
    expect(env.engine.uploadState(bookId)).toBeNull();
  });

  it("an edited copy with the same pdfID attaches to the Mac's book", async () => {
    await pair(env);
    const macSha = await sha256Hex(PDF);
    const seeded = env.server.seedBook({
      sha256: macSha,
      bytes: PDF,
      format: "pdf",
      title: "Moby Dick",
      filename: "Moby Dick.pdf",
      docId: "c0ffee01",
    });
    const { bookId, prepared } = await add(env, PDF_EDITED, "Moby Dick (edited).pdf");
    expect(prepared.docId).toBe("c0ffee01");
    await env.engine.flush();
    expect(env.engine.uploadState(bookId)).toBeNull();
    expect(env.engine.uploadState(seeded.bookId)).toBeNull();
    const listed = await serverBook(env, prepared.sha256);
    expect(listed?.bookId).toBe(seeded.bookId);
    expect(listed?.files.map((file) => file.sha256)).toEqual([macSha, prepared.sha256]);
    expect(env.engine.listedBooks().some((book) => book.bookId === seeded.bookId)).toBe(true);
  });

  it("an edited copy of a book this phone already registered is uploaded and attached too", async () => {
    await pair(env);
    const first = await add(env, PDF);
    await env.engine.flush();
    const edited = await add(env, PDF_EDITED, "Moby Dick (edited).pdf");
    expect(edited.bookId).toBe(first.bookId);
    await env.engine.flush();
    const listed = await serverBook(env, edited.prepared.sha256);
    expect(listed?.bookId).toBe(first.bookId);
    expect(listed?.files.map((file) => [file.sha256, file.hasBlob])).toEqual([
      [first.prepared.sha256, true],
      [edited.prepared.sha256, true],
    ]);
  });

  it("keeps local HTML through refresh, restart and unpair without queuing uploads or changes", async () => {
    const bytes = new TextEncoder().encode("<h1>Harbor</h1>");
    const { prepared, bookId } = await add(env, bytes, "Guide.HTM");
    expect(prepared).toMatchObject({ format: "html", filename: "Guide.HTM", title: "Guide" });
    expect(env.engine.uploadState(bookId)).toBeNull();
    expect((await add(env, bytes, "Guide.html")).existing).toBe(true);
    await pair(env);
    env.requests.length = 0;
    await env.engine.putHighlight(bookId, {
      id: "h_html", color: 1, cfi: "mdloc(s=0,a=reader-html-0)", quote: "Harbor",
      prefix: "", suffix: "", rects: [], extras: {},
    });
    env.engine.updatePosition(bookId, { format: "markdown", anchor: "mdloc(s=0,a=reader-html-0)" });
    expect(env.engine.status().pendingCount).toBe(0);
    await env.engine.flush();
    expect(env.requests.filter((request) => !request.startsWith("GET "))).toEqual([]);

    const md = await add(env, bytes, "Guide.md");
    expect(md.bookId).not.toBe(bookId);
    await env.engine.flush();
    const refreshed = await env.engine.refreshLibrary();
    expect(refreshed.map((book) => book.bookId)).toEqual(expect.arrayContaining([bookId, md.bookId]));
    const restarted = env.make();
    await restarted.start();
    expect(restarted.listedBooks().some((book) => book.bookId === bookId)).toBe(true);
    await restarted.unpair();
    expect(restarted.listedBooks()).toMatchObject([{ bookId, format: "html" }]);
  });

  it("imports, uploads, registers, and syncs highlights and position for a Markdown file", async () => {
    await pair(env);
    const mdBytes = new TextEncoder().encode("# Field Notes\n\nSyncing markdown works across Mac and phone.\n");
    expect(bookFilename("Notes.md", "file:///picked/Notes.md", "markdown")).toBe("Notes.md");
    expect(bookFilename("Guide.markdown", "file:///picked/Guide.markdown", "markdown")).toBe("Guide.markdown");
    expect(bookFilename("Draft", "file:///picked/Draft", "markdown")).toBe("Draft.md");

    const { prepared, bookId, existing } = await add(env, mdBytes, "Field Notes.md");
    expect(existing).toBe(false);
    expect(prepared.format).toBe("markdown");
    expect(prepared.docId).toBeUndefined();
    expect(prepared.filename).toBe("Field Notes.md");
    expect(prepared.title).toBe("Field Notes");

    await env.engine.flush();
    expect(env.engine.uploadState(bookId)).toBeNull();

    await env.engine.putHighlight(bookId, {
      id: "h_md_1",
      color: 2,
      cfi: "mdloc(s=0,a=field-notes,o=0,e=16)",
      section: "Field Notes",
      quote: "Syncing markdown",
      prefix: "",
      suffix: " works",
      rects: [],
      extras: {},
    });
    env.engine.updatePosition(bookId, {
      format: "markdown",
      anchor: "mdloc(s=0,a=field-notes)",
      progression: 0.35,
    });
    await env.clock.advance(2_500);
    await env.engine.flush();

    const booksRes = await env.server.fetch(`${BASE}/v1/books`, {
      headers: { authorization: `Bearer ${env.session.credential}` },
    });
    const booksBody = (await booksRes.json()) as {
      books: { bookId: string; format: string; files: { sha256: string; hasBlob: boolean }[] }[];
    };
    const listed = booksBody.books.find((item) => item.bookId === bookId);
    expect(listed?.format).toBe("markdown");
    expect(listed?.files[0]?.hasBlob).toBe(true);
    expect(env.server.appliedChanges.some((change) => change.bookId === bookId && change.kind === "position")).toBe(true);
  });
});
