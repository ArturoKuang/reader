/**
 * Compact Draft 2020-12 JSON Schema validator for generated `*.schema.json` files
 * plus TailDrive rev 3.2 HTTP response validation (`FAKE_VALIDATE=1` in `fake-sync-server.ts`).
 */

import fs from "node:fs";
import path from "node:path";

export interface SchemaObject {
  $id?: string;
  $ref?: string;
  $defs?: Record<string, SchemaObject>;
  type?: string | string[];
  const?: unknown;
  enum?: unknown[];
  properties?: Record<string, SchemaObject>;
  required?: string[];
  additionalProperties?: boolean | SchemaObject;
  items?: SchemaObject;
  minItems?: number;
  maxItems?: number;
  minLength?: number;
  maxLength?: number;
  pattern?: string;
  minimum?: number;
  maximum?: number;
  allOf?: SchemaObject[];
  anyOf?: SchemaObject[];
  oneOf?: SchemaObject[];
  if?: SchemaObject;
  then?: SchemaObject;
  else?: SchemaObject;
}

export interface ValidationError {
  path: string;
  message: string;
}

const isObj = (v: unknown): v is Record<string, unknown> =>
  typeof v === "object" && v !== null && !Array.isArray(v);

const deepEq = (a: unknown, b: unknown): boolean => {
  if (a === b) return true;
  if (typeof a !== typeof b || a === null || b === null) return false;
  if (Array.isArray(a) && Array.isArray(b)) {
    return a.length === b.length && a.every((v, i) => deepEq(v, b[i]));
  }
  if (isObj(a) && isObj(b)) {
    const ka = Object.keys(a);
    return ka.length === Object.keys(b).length && ka.every((k) => k in b && deepEq(a[k], b[k]));
  }
  return false;
};

const matchesType = (v: unknown, t: string): boolean => {
  if (t === "null") return v === null;
  if (t === "array") return Array.isArray(v);
  if (t === "object") return isObj(v);
  if (t === "integer") return typeof v === "number" && Number.isInteger(v);
  if (t === "number") return typeof v === "number" && Number.isFinite(v);
  return typeof v === t;
};

const KNOWN_ERRORS = new Set([
  "unauthorized", "forbidden", "not_found", "bad_request", "change_id_reused",
  "hash_mismatch", "range_not_satisfiable", "too_large", "already_resolved",
  "stale_base", "upload_offset_mismatch", "rate_limited", "server_busy",
  "not_owner", "use_register", "unknown_book", "bad_base", "disk_full", "quota_exceeded",
]);

const obj = (
  required: string[],
  properties: Record<string, SchemaObject>,
): SchemaObject => ({ type: "object", additionalProperties: false, required, properties });

const STR1: SchemaObject = { type: "string", minLength: 1 };
const INT0: SchemaObject = { type: "integer", minimum: 0 };
const INT1: SchemaObject = { type: "integer", minimum: 1 };
const SHA256_REF: SchemaObject = { $ref: "common.schema.json#/$defs/sha256" };
const FP_REF: SchemaObject = { $ref: "common.schema.json#/$defs/fingerprint" };

const ROUTE_SCHEMAS: { method: string; match: (p: string) => boolean; schema: SchemaObject }[] = [
  { method: "GET", match: (p) => p === "/v1/health", schema: obj(["ok", "serverId", "serverVersion", "protocol", "seq"], { ok: { type: "boolean" }, serverId: STR1, serverVersion: { type: "string" }, protocol: INT1, seq: INT0 }) },
  { method: "POST", match: (p) => p === "/v1/pairing/tokens", schema: obj(["token", "expiresAt", "qr"], { token: STR1, expiresAt: STR1, qr: { type: "string", pattern: "^readersync://pair\\?" } }) },
  { method: "POST", match: (p) => p === "/v1/pairing/redeem", schema: obj(["deviceId", "credential", "serverId", "kind"], { deviceId: STR1, credential: STR1, serverId: STR1, kind: { enum: ["mac", "phone"] } }) },
  { method: "GET", match: (p) => p === "/v1/devices", schema: obj(["devices"], { devices: { type: "array", items: obj(["deviceId", "name", "platform", "kind", "createdAt", "revoked"], { deviceId: STR1, name: { type: "string" }, platform: { type: "string" }, kind: { enum: ["mac", "phone"] }, createdAt: STR1, lastSeenAt: { type: ["string", "null"] }, revoked: { type: "boolean" } }) } }) },
  { method: "GET", match: (p) => p === "/v1/books", schema: obj(["books"], { books: { type: "array", items: obj(["bookId", "title", "filename", "format", "sha256", "size", "hasBlob", "files", "version", "seq"], { bookId: FP_REF, title: { type: "string" }, filename: { type: "string" }, format: { enum: ["pdf", "epub", "markdown"] }, docId: { type: ["string", "null"] }, sha256: SHA256_REF, size: INT0, hasBlob: { type: "boolean" }, files: { type: "array", items: obj(["sha256", "size", "hasBlob"], { sha256: SHA256_REF, size: INT0, hasBlob: { type: "boolean" } }) }, version: INT1, seq: INT1 }) } }) },
  { method: "POST", match: (p) => p === "/v1/books" || p === "/v1/books/register", schema: obj(["status", "bookId", "book"], { status: { enum: ["created", "attached", "existing"] }, bookId: FP_REF, book: { $ref: "envelope.schema.json" } }) },
  { method: "POST", match: (p) => p === "/v1/changes", schema: obj(["batchId", "seq", "results"], { batchId: STR1, seq: INT0, results: { type: "array", items: obj(["changeId", "status"], { changeId: STR1, status: { enum: ["applied", "noop", "conflict", "rejected"] }, version: INT1, seq: INT1, conflictId: STR1, error: obj(["code", "message"], { code: STR1, message: { type: "string" } }) }) } }) },
  { method: "GET", match: (p) => p === "/v1/changes", schema: obj(["changes", "cursor", "hasMore", "serverId"], { changes: { type: "array", items: { $ref: "envelope.schema.json" } }, cursor: INT0, hasMore: { type: "boolean" }, serverId: STR1 }) },
  { method: "GET", match: (p) => p === "/v1/conflicts", schema: obj(["conflicts"], { conflicts: { type: "array", items: { $ref: "conflict.schema.json" } } }) },
  { method: "POST", match: (p) => /^\/v1\/conflicts\/[^/]+\/resolve$/.test(p), schema: obj(["status", "version", "seq"], { status: { const: "applied" }, version: INT1, seq: INT1 }) },
  { method: "PUT", match: (p) => /^\/v1\/blobs\/[0-9a-f]{64}$/.test(p), schema: obj(["ok", "sha256"], { ok: { type: "boolean" }, sha256: SHA256_REF }) },
];

export class SpecSchemaValidator {
  private readonly byName = new Map<string, SchemaObject>();
  private readonly byId = new Map<string, SchemaObject>();

  constructor(schemasDir: string) {
    const entries = fs.readdirSync(schemasDir).filter((n) => n.endsWith(".schema.json")).sort();
    if (entries.length === 0) throw new Error(`No *.schema.json files found in ${schemasDir}`);
    for (const name of entries) {
      const parsed = JSON.parse(fs.readFileSync(path.join(schemasDir, name), "utf8")) as SchemaObject;
      this.byName.set(name, parsed);
      if (typeof parsed.$id === "string") this.byId.set(parsed.$id, parsed);
    }
  }

  validateHttpResponse(method: string, pathname: string, status: number, body: unknown): ValidationError[] {
    if (status >= 400) {
      if (!isObj(body) || !isObj(body.error)) return [{ path: "$", message: "missing error object" }];
      const errs: ValidationError[] = [];
      if (typeof body.error.code !== "string" || !KNOWN_ERRORS.has(body.error.code)) {
        errs.push({ path: "$.error.code", message: `unknown error code ${JSON.stringify(body.error.code)}` });
      }
      if (typeof body.error.message !== "string") {
        errs.push({ path: "$.error.message", message: "error.message must be string" });
      }
      return errs;
    }
    if (status === 204) return [];
    const norm = pathname === "/v1/reader" ? "/" : pathname.startsWith("/v1/reader/") ? pathname.slice(10) : pathname;
    if (method === "PUT" && /^\/v1\/blobs\/[0-9a-f]{64}$/.test(norm) && (body === undefined || body === null)) return [];
    const route = ROUTE_SCHEMAS.find((r) => r.method === method && r.match(norm));
    if (!route) return [{ path: "$", message: `no validator for ${method} ${norm} (${status})` }];
    return this.validate(route.schema, route.schema, body, "$");
  }

  private resolveRef(ref: string, root: SchemaObject): { schema: SchemaObject; root: SchemaObject } | null {
    const [doc, frag = ""] = ref.split("#");
    const target = doc === "" ? root : (this.byId.get(doc) ?? this.byName.get(doc) ?? this.byName.get(path.basename(doc)));
    if (!target) return null;
    if (!frag || frag === "/") return { schema: target, root: target };
    let cur: unknown = target;
    for (const part of frag.replace(/^\//, "").split("/").map((t) => t.replace(/~1/g, "/").replace(/~0/g, "~"))) {
      if (!isObj(cur) || !(part in cur)) return null;
      cur = cur[part];
    }
    return isObj(cur) ? { schema: cur as SchemaObject, root: target } : null;
  }

  private validate(schema: SchemaObject, root: SchemaObject, v: unknown, at: string): ValidationError[] {
    const errs: ValidationError[] = [];
    if (schema.$ref) {
      const r = this.resolveRef(schema.$ref, root);
      if (!r) errs.push({ path: at, message: `unresolved $ref ${schema.$ref}` });
      else errs.push(...this.validate(r.schema, r.root, v, at));
    }
    if (schema.type !== undefined) {
      const ts = Array.isArray(schema.type) ? schema.type : [schema.type];
      if (!ts.some((t) => matchesType(v, t))) {
        errs.push({ path: at, message: `expected ${ts.join("|")}` });
        return errs;
      }
    }
    if ("const" in schema && !deepEq(v, schema.const)) errs.push({ path: at, message: `expected const ${JSON.stringify(schema.const)}` });
    if (schema.enum && !schema.enum.some((e) => deepEq(v, e))) errs.push({ path: at, message: `value not in enum` });
    if (typeof v === "string") {
      const len = [...v].length;
      if (schema.minLength !== undefined && len < schema.minLength) errs.push({ path: at, message: `length < ${schema.minLength}` });
      if (schema.maxLength !== undefined && len > schema.maxLength) errs.push({ path: at, message: `length > ${schema.maxLength}` });
      if (schema.pattern !== undefined && !new RegExp(schema.pattern, "u").test(v)) errs.push({ path: at, message: `pattern mismatch ${schema.pattern}` });
    }
    if (typeof v === "number") {
      if (schema.minimum !== undefined && v < schema.minimum) errs.push({ path: at, message: `< ${schema.minimum}` });
      if (schema.maximum !== undefined && v > schema.maximum) errs.push({ path: at, message: `> ${schema.maximum}` });
    }
    if (Array.isArray(v)) {
      if (schema.minItems !== undefined && v.length < schema.minItems) errs.push({ path: at, message: `minItems ${schema.minItems}` });
      if (schema.maxItems !== undefined && v.length > schema.maxItems) errs.push({ path: at, message: `maxItems ${schema.maxItems}` });
      if (schema.items) v.forEach((item, i) => errs.push(...this.validate(schema.items!, root, item, `${at}[${i}]`)));
    }
    if (isObj(v)) {
      for (const req of schema.required ?? []) {
        if (!(req in v)) errs.push({ path: `${at}.${req}`, message: `missing required "${req}"` });
      }
      const props = schema.properties ?? {};
      for (const [k, val] of Object.entries(v)) {
        if (k in props) errs.push(...this.validate(props[k], root, val, `${at}.${k}`));
        else if (schema.additionalProperties === false) errs.push({ path: `${at}.${k}`, message: `additional property "${k}" not allowed` });
        else if (isObj(schema.additionalProperties)) errs.push(...this.validate(schema.additionalProperties, root, val, `${at}.${k}`));
      }
    }
    for (const sub of schema.allOf ?? []) errs.push(...this.validate(sub, root, v, at));
    if (schema.anyOf && !schema.anyOf.some((sub) => this.validate(sub, root, v, at).length === 0)) {
      errs.push({ path: at, message: "matched none of anyOf" });
    }
    if (schema.oneOf) {
      const n = schema.oneOf.filter((sub) => this.validate(sub, root, v, at).length === 0).length;
      if (n !== 1) errs.push({ path: at, message: `expected 1 oneOf match, got ${n}` });
    }
    if (schema.if) {
      const ok = this.validate(schema.if, root, v, at).length === 0;
      if (ok && schema.then) errs.push(...this.validate(schema.then, root, v, at));
      else if (!ok && schema.else) errs.push(...this.validate(schema.else, root, v, at));
    }
    return errs;
  }
}
