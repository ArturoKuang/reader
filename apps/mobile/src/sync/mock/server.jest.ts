import { afterAll, describe, expect, it } from "@jest/globals";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { SpecSchemaValidator } from "./schemaValidator";
import { MockSyncServer } from "./server";

const MAKE_SCHEMAS = path.resolve(__dirname, "../../../../../docs/sync-design/tools/make_schemas.py");
const SCHEMAS_DIR = fs.mkdtempSync(path.join(os.tmpdir(), "reader-server-schemas-"));
execFileSync("python3", ["-I", MAKE_SCHEMAS, SCHEMAS_DIR], { stdio: "ignore" });
afterAll(() => {
  fs.rmSync(SCHEMAS_DIR, { recursive: true, force: true });
});
const FP = `sha256:${"ab".repeat(32)}`;
const HEX = "cd".repeat(32);

describe("SpecSchemaValidator", () => {
  const validator = new SpecSchemaValidator(SCHEMAS_DIR);

  it("loads all generated spec schemas and accepts valid instances", () => {
    expect(validator.schemaNames()).toEqual(
      expect.arrayContaining([
        "book.schema.json",
        "common.schema.json",
        "conflict.schema.json",
        "envelope.schema.json",
        "highlight.schema.json",
        "lookup.schema.json",
        "note.schema.json",
        "position.schema.json",
        "word.schema.json",
      ]),
    );

    const hl = {
      color: 3,
      page: 12,
      cfi: null,
      quote: "q",
      prefix: "a",
      suffix: "b",
      section: null,
      rects: [[72, 640.1, 310.5, 652.3]],
      noteId: `n_${"0".repeat(32)}`,
      extras: { future: { x: 1 } },
    };
    const note = {
      quote: "q",
      prefix: "",
      suffix: "",
      ai: false,
      scope: "passage",
      body: "hi",
      highlightId: "h_1",
      created: "2026-11-22T08:00:00Z",
      updated: null,
      extras: {},
    };
    const word = { word: "ice cream", definition: "d", learned: false, extras: {} };
    const lookup = {
      wordId: "w_ice cream",
      quote: "ice cream",
      prefix: "",
      suffix: "",
      sentence: "s",
      date: "2026-11-22T08:00:00Z",
      extras: {},
    };
    const posPdf = {
      bookId: FP,
      deviceId: "dev_a",
      locator: { format: "pdf", page: 12, point: { x: 72.0, y: 640.5 } },
      extras: {},
    };
    const posEpub = {
      bookId: FP,
      deviceId: "dev_a",
      locator: { format: "epub", cfi: "epubcfi(/6/4!/4/2/1:0)", progression: 0.42 },
      extras: {},
    };

    expect(validator.validateSchema("highlight.schema.json", hl)).toEqual([]);
    expect(validator.validateSchema("note.schema.json", note)).toEqual([]);
    expect(validator.validateSchema("word.schema.json", word)).toEqual([]);
    expect(validator.validateSchema("lookup.schema.json", lookup)).toEqual([]);
    expect(validator.validateSchema("position.schema.json", posPdf)).toEqual([]);
    expect(validator.validateSchema("position.schema.json", posEpub)).toEqual([]);
    expect(
      validator.validateSchema("envelope.schema.json", {
        bookId: FP,
        kind: "note",
        id: "n_1",
        version: 2,
        baseVersion: 1,
        deleted: true,
        deviceId: "dev_a",
        changeId: "c_1",
        clientTime: null,
        seq: 2,
        payload: null,
      }),
    ).toEqual([]);
  });

  it("rejects schema violations including unknown top-level fields and invalid positions", () => {
    expect(
      validator.validateSchema("highlight.schema.json", {
        color: 9,
        quote: "q",
        prefix: "",
        suffix: "",
        extras: {},
      }).length,
    ).toBeGreaterThan(0);

    expect(
      validator.validateSchema("highlight.schema.json", {
        color: 1,
        quote: "q",
        prefix: "",
        suffix: "",
        unknownField: true,
        extras: {},
      }).length,
    ).toBeGreaterThan(0);

    expect(
      validator.validateSchema("envelope.schema.json", {
        bookId: FP,
        kind: "position",
        id: `p_${FP}_dev_a`,
        version: 1,
        baseVersion: 0,
        deleted: true,
        deviceId: "dev_a",
        changeId: "c_1",
        clientTime: null,
        seq: 1,
        payload: {
          bookId: FP,
          deviceId: "dev_a",
          locator: { format: "pdf", page: 1 },
          extras: {},
        },
      }).length,
    ).toBeGreaterThan(0);
  });
});

describe("MockSyncServer rev 3.2 endpoints", () => {
  it("issues pairing tokens on loopback or with mac auth, revokes devices, and validates responses", async () => {
    const validator = new SpecSchemaValidator(SCHEMAS_DIR);
    const server = new MockSyncServer({
      serverId: "srv_rev32",
      baseUrl: "http://127.0.0.1:9999/v1/reader",
      now: () => "2026-11-28T10:00:00.000Z",
    });

    // Non-loopback without credential is rejected.
    const unauth = await server.fetch(
      "http://127.0.0.1:9999/v1/reader/v1/pairing/tokens",
      { method: "POST", body: JSON.stringify({ kind: "mac" }) },
      { loopback: false },
    );
    expect(unauth.status).toBe(401);

    // Loopback issues mac token and v=2 QR.
    const macTokResp = await server.fetch(
      "http://127.0.0.1:9999/v1/reader/v1/pairing/tokens",
      { method: "POST", body: JSON.stringify({ kind: "mac" }) },
      { loopback: true },
    );
    expect(macTokResp.status).toBe(200);
    const macTok = (await macTokResp.json()) as { token: string; expiresAt: string; qr: string };
    expect(validator.validateHttpResponse("POST", "/v1/reader/v1/pairing/tokens", 200, macTok)).toEqual([]);
    expect(macTok.qr).toContain("readersync://pair?v=2&url=http://127.0.0.1:9999/v1/reader");

    // Redeem mac token with platform="macos" gets kind="mac".
    const macRedeemResp = await server.fetch("http://127.0.0.1:9999/v1/reader/v1/pairing/redeem", {
      method: "POST",
      body: JSON.stringify({ token: macTok.token, deviceId: "mac-1", name: "Mac", platform: "macos" }),
    });
    expect(macRedeemResp.status).toBe(200);
    const macRedeem = (await macRedeemResp.json()) as { credential: string; kind: string };
    expect(macRedeem.kind).toBe("mac");
    expect(validator.validateHttpResponse("POST", "/v1/reader/v1/pairing/redeem", 200, macRedeem)).toEqual([]);

    // Mac issues phone token, phone redeems, then Mac revokes phone.
    const phoneTokResp = await server.fetch("http://127.0.0.1:9999/v1/reader/v1/pairing/tokens", {
      method: "POST",
      headers: { authorization: `Bearer ${macRedeem.credential}` },
      body: JSON.stringify({ kind: "phone" }),
    });
    expect(phoneTokResp.status).toBe(200);
    const phoneTok = (await phoneTokResp.json()) as { token: string };
    const phoneRedeemResp = await server.fetch("http://127.0.0.1:9999/v1/reader/v1/pairing/redeem", {
      method: "POST",
      body: JSON.stringify({ token: phoneTok.token, deviceId: "phone-1", name: "Phone", platform: "android", appVersion: "1.0" }),
    });
    const phoneRedeem = (await phoneRedeemResp.json()) as { credential: string; kind: string };
    expect(phoneRedeem.kind).toBe("phone");

    const devicesResp = await server.fetch("http://127.0.0.1:9999/v1/reader/v1/devices", {
      headers: { authorization: `Bearer ${macRedeem.credential}` },
    });
    const devicesBody = await devicesResp.json();
    expect(validator.validateHttpResponse("GET", "/v1/reader/v1/devices", 200, devicesBody)).toEqual([]);

    const revokeResp = await server.fetch("http://127.0.0.1:9999/v1/reader/v1/devices/phone-1", {
      method: "DELETE",
      headers: { authorization: `Bearer ${macRedeem.credential}` },
    });
    expect(revokeResp.status).toBe(204);

    const revokedCall = await server.fetch("http://127.0.0.1:9999/v1/reader/v1/books", {
      headers: { authorization: `Bearer ${phoneRedeem.credential}` },
    });
    expect(revokedCall.status).toBe(401);
  });

  it("supports HEAD/resumable PUT blobs, seedBook, null tombstones, highlight noteId, and ResolveRequest", async () => {
    const validator = new SpecSchemaValidator(SCHEMAS_DIR);
    const server = new MockSyncServer({
      serverId: "srv_rev32",
      now: () => "2026-11-28T10:00:00.000Z",
    });
    const macCred = server.pairDevice({ deviceId: "mac-1", name: "Mac", platform: "macos", kind: "mac" });
    const phoneCred = server.pairDevice({ deviceId: "phone-1", name: "Phone", platform: "ios", kind: "phone" });

    // Seed a book and verify HEAD/GET.
    const seedBytes = new TextEncoder().encode("seeded pdf bytes");
    const seeded = server.seedBook({
      sha256: HEX,
      bytes: seedBytes,
      title: "Seeded",
      filename: "seeded.pdf",
      format: "pdf",
    });
    expect(seeded.status).toBe("created");
    const headSeeded = await server.fetch(`http://127.0.0.1/v1/reader/v1/blobs/${HEX}`, {
      method: "HEAD",
      headers: { authorization: `Bearer ${macCred}` },
    });
    expect(headSeeded.status).toBe(200);
    expect(headSeeded.headers.get("content-length")).toBe(String(seedBytes.byteLength));

    // Missing blob HEAD returns 404 with Upload-Offset: 0; resumable PUT completes it.
    const hex2 = "ef".repeat(32);
    const headMissing = await server.fetch(`http://127.0.0.1/v1/reader/v1/blobs/${hex2}`, {
      method: "HEAD",
      headers: { authorization: `Bearer ${macCred}` },
    });
    expect(headMissing.status).toBe(404);
    expect(headMissing.headers.get("upload-offset")).toBe("0");

    const part1 = await server.fetch(`http://127.0.0.1/v1/reader/v1/blobs/${hex2}`, {
      method: "PUT",
      headers: { authorization: `Bearer ${macCred}`, "content-range": "bytes 0-3/8" },
      body: new Uint8Array([1, 2, 3, 4]),
    });
    expect(part1.status).toBe(202);
    expect(part1.headers.get("upload-offset")).toBe("4");

    const part2 = await server.fetch(`http://127.0.0.1/v1/reader/v1/blobs/${hex2}`, {
      method: "PUT",
      headers: { authorization: `Bearer ${macCred}`, "content-range": "bytes 4-7/8" },
      body: new Uint8Array([5, 6, 7, 8]),
    });
    expect(part2.status).toBe(201);

    // Push highlight with noteId + tombstone with payload: null + conflict + ResolveRequest.
    const push1 = await server.fetch("http://127.0.0.1/v1/reader/v1/changes", {
      method: "POST",
      headers: { authorization: `Bearer ${macCred}`, "content-type": "application/json" },
      body: JSON.stringify({
        batchId: "b_1",
        changes: [
          {
            changeId: "c_h1",
            bookId: seeded.bookId,
            kind: "highlight",
            id: "h_1",
            baseVersion: 0,
            deleted: false,
            clientTime: "2026-11-28T10:00:00Z",
            payload: { color: 2, quote: "hello", prefix: "", suffix: "", noteId: "n_1", extras: {} },
          },
          {
            changeId: "c_n1",
            bookId: seeded.bookId,
            kind: "note",
            id: "n_1",
            baseVersion: 0,
            deleted: false,
            clientTime: "2026-11-28T10:00:00Z",
            payload: { quote: "hello", prefix: "", suffix: "", ai: false, scope: "passage", body: "v1", extras: {} },
          },
        ],
      }),
    });
    const push1Body = (await push1.json()) as { results: { status: string }[] };
    expect(push1Body.results.every((r) => r.status === "applied")).toBe(true);
    expect(validator.validateHttpResponse("POST", "/v1/reader/v1/changes", 200, push1Body)).toEqual([]);

    // Delete note with payload: null (Mac wire shape).
    const delResp = await server.fetch("http://127.0.0.1/v1/reader/v1/changes", {
      method: "POST",
      headers: { authorization: `Bearer ${macCred}`, "content-type": "application/json" },
      body: JSON.stringify({
        batchId: "b_del",
        changes: [
          {
            changeId: "c_del",
            bookId: seeded.bookId,
            kind: "note",
            id: "n_1",
            baseVersion: 1,
            deleted: true,
            clientTime: "2026-11-28T10:01:00Z",
            payload: null,
          },
        ],
      }),
    });
    const delBody = (await delResp.json()) as { results: { status: string }[] };
    expect(delBody.results[0]?.status).toBe("applied");

    // Open conflict on h_1 and resolve with full ResolveRequest.
    await server.fetch("http://127.0.0.1/v1/reader/v1/changes", {
      method: "POST",
      headers: { authorization: `Bearer ${macCred}`, "content-type": "application/json" },
      body: JSON.stringify({
        batchId: "b_m2",
        changes: [
          {
            changeId: "c_m2",
            bookId: seeded.bookId,
            kind: "highlight",
            id: "h_1",
            baseVersion: 1,
            deleted: false,
            clientTime: "2026-11-28T10:02:00Z",
            payload: { color: 4, quote: "mac", prefix: "", suffix: "", extras: {} },
          },
        ],
      }),
    });
    const conflictPush = await server.fetch("http://127.0.0.1/v1/reader/v1/changes", {
      method: "POST",
      headers: { authorization: `Bearer ${phoneCred}`, "content-type": "application/json" },
      body: JSON.stringify({
        batchId: "b_p2",
        changes: [
          {
            changeId: "c_p2",
            bookId: seeded.bookId,
            kind: "highlight",
            id: "h_1",
            baseVersion: 1,
            deleted: false,
            clientTime: "2026-11-28T10:02:01Z",
            payload: { color: 5, quote: "phone", prefix: "", suffix: "", extras: {} },
          },
        ],
      }),
    });
    const conflictBody = (await conflictPush.json()) as { results: { status: string; conflictId?: string }[] };
    expect(conflictBody.results[0]?.status).toBe("conflict");
    const conflictId = conflictBody.results[0]?.conflictId ?? "";

    const resolveResp = await server.fetch(`http://127.0.0.1/v1/reader/v1/conflicts/${conflictId}/resolve`, {
      method: "POST",
      headers: { authorization: `Bearer ${macCred}`, "content-type": "application/json" },
      body: JSON.stringify({
        changeId: "c_res1",
        baseVersion: 2,
        deleted: false,
        payload: { color: 6, quote: "resolved", prefix: "", suffix: "", extras: {} },
      }),
    });
    expect(resolveResp.status).toBe(200);
    const resolveBody = (await resolveResp.json()) as { status: string; version: number; seq: number };
    expect(resolveBody.status).toBe("applied");
    expect(resolveBody.version).toBe(3);
    expect(validator.validateHttpResponse("POST", `/v1/reader/v1/conflicts/${conflictId}/resolve`, 200, resolveBody)).toEqual([]);

    const pullResp = await server.fetch("http://127.0.0.1/v1/reader/v1/changes?since=0&limit=100", {
      headers: { authorization: `Bearer ${phoneCred}` },
    });
    const pullBody = await pullResp.json();
    expect(validator.validateHttpResponse("GET", "/v1/reader/v1/changes", 200, pullBody)).toEqual([]);
  });
});
