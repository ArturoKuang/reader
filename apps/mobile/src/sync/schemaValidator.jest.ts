import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { SpecSchemaValidator } from "../../test-support/sync-mock/schemaValidator";

const REPO_ROOT = path.resolve(__dirname, "../../../..");
const MAKE_SCHEMAS = path.join(REPO_ROOT, "docs/sync-design/tools/make_schemas.py");

describe("SpecSchemaValidator", () => {
  let tmpDir: string;
  let validator: SpecSchemaValidator;

  beforeAll(() => {
    tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "reader-schema-validator-"));
    execFileSync("python3", [MAKE_SCHEMAS, tmpDir], { stdio: "pipe" });
    validator = new SpecSchemaValidator(tmpDir);
  });

  afterAll(() => {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  });

  it("accepts valid rev 3.2 responses and known error payloads", () => {
    expect(
      validator.validateHttpResponse("GET", "/v1/reader/v1/health", 200, {
        ok: true,
        serverId: "srv_1",
        serverVersion: "1.0.0",
        protocol: 1,
        seq: 0,
      }),
    ).toEqual([]);

    expect(
      validator.validateHttpResponse("GET", "/v1/changes", 200, {
        changes: [],
        cursor: 0,
        hasMore: false,
        serverId: "srv_1",
      }),
    ).toEqual([]);

    expect(
      validator.validateHttpResponse("PUT", `/v1/blobs/${"a".repeat(64)}`, 507, {
        error: { code: "disk_full", message: "Mac mini is full" },
      }),
    ).toEqual([]);
  });

  it("rejects unknown error codes, missing required fields, wrong types, extra keys, and unknown routes", () => {
    expect(
      validator.validateHttpResponse("GET", "/v1/health", 500, {
        error: { code: "not_a_real_error_code", message: "boom" },
      }).length,
    ).toBeGreaterThan(0);

    expect(
      validator.validateHttpResponse("GET", "/v1/health", 200, {
        ok: true,
        serverVersion: "1.0.0",
        protocol: 1,
        seq: 0,
      }),
    ).toEqual(
      expect.arrayContaining([expect.objectContaining({ path: "$.serverId" })]),
    );

    expect(
      validator.validateHttpResponse("GET", "/v1/health", 200, {
        ok: true,
        serverId: "srv_1",
        serverVersion: "1.0.0",
        protocol: 1,
        seq: "0",
      }),
    ).toEqual(
      expect.arrayContaining([expect.objectContaining({ path: "$.seq" })]),
    );

    expect(
      validator.validateHttpResponse("GET", "/v1/health", 200, {
        ok: true,
        serverId: "srv_1",
        serverVersion: "1.0.0",
        protocol: 1,
        seq: 0,
        unexpected: true,
      }),
    ).toEqual(
      expect.arrayContaining([expect.objectContaining({ path: "$.unexpected" })]),
    );

    expect(
      validator.validateHttpResponse("POST", "/v1/books/register", 200, {
        status: "created",
        bookId: "not-a-sha256-fingerprint",
        book: {},
      }).length,
    ).toBeGreaterThan(0);

    expect(
      validator.validateHttpResponse("GET", "/v1/unknown-endpoint", 200, {}),
    ).toEqual([expect.objectContaining({ message: expect.stringContaining("no validator") })]);
  });
});
