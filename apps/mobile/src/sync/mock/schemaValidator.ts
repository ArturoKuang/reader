/**
 * Zero-dependency Draft 2020-12 JSON Schema validator for `docs/sync-design/spec/schemas/*.schema.json`
 * plus TailDrive rev 3.2 HTTP response validation used by `fake-sync-server.ts` under `FAKE_VALIDATE=1`.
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

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function deepEqual(left: unknown, right: unknown): boolean {
  if (left === right) return true;
  if (typeof left !== typeof right || left === null || right === null) return false;
  if (Array.isArray(left) && Array.isArray(right)) {
    return left.length === right.length && left.every((item, index) => deepEqual(item, right[index]));
  }
  if (isPlainObject(left) && isPlainObject(right)) {
    const leftKeys = Object.keys(left);
    const rightKeys = Object.keys(right);
    if (leftKeys.length !== rightKeys.length) return false;
    return leftKeys.every((key) => Object.prototype.hasOwnProperty.call(right, key) && deepEqual(left[key], right[key]));
  }
  return false;
}

function matchesSingleType(value: unknown, expected: string): boolean {
  switch (expected) {
    case "null":
      return value === null;
    case "boolean":
      return typeof value === "boolean";
    case "string":
      return typeof value === "string";
    case "number":
      return typeof value === "number" && Number.isFinite(value);
    case "integer":
      return typeof value === "number" && Number.isInteger(value);
    case "array":
      return Array.isArray(value);
    case "object":
      return isPlainObject(value);
    default:
      return false;
  }
}

function decodePointerToken(token: string): string {
  return token.replace(/~1/g, "/").replace(/~0/g, "~");
}

function resolvePointer(root: SchemaObject, pointer: string): SchemaObject | null {
  if (pointer === "" || pointer === "/") return root;
  const parts = pointer.replace(/^\//, "").split("/").map(decodePointerToken);
  let current: unknown = root;
  for (const part of parts) {
    if (!isPlainObject(current) || !(part in current)) return null;
    current = current[part];
  }
  return isPlainObject(current) ? (current as SchemaObject) : null;
}

function stripReaderPrefix(pathname: string): string {
  const prefix = "/v1/reader";
  if (pathname === prefix) return "/";
  if (pathname.startsWith(`${prefix}/`)) return pathname.slice(prefix.length);
  return pathname;
}

const KNOWN_ERROR_CODES = new Set<string>([
  "unauthorized",
  "forbidden",
  "not_found",
  "bad_request",
  "change_id_reused",
  "hash_mismatch",
  "range_not_satisfiable",
  "too_large",
  "already_resolved",
  "stale_base",
  "upload_offset_mismatch",
  "rate_limited",
  "server_busy",
  "not_owner",
  "use_register",
  "unknown_book",
  "bad_base",
  "disk_full",
  "quota_exceeded",
]);

export class SpecSchemaValidator {
  private readonly byName = new Map<string, SchemaObject>();
  private readonly byId = new Map<string, SchemaObject>();

  constructor(schemasDir: string) {
    const entries = fs
      .readdirSync(schemasDir)
      .filter((name) => name.endsWith(".schema.json"))
      .sort();
    if (entries.length === 0) {
      throw new Error(`No *.schema.json files found in ${schemasDir}`);
    }
    for (const name of entries) {
      const fullPath = path.join(schemasDir, name);
      const parsed = JSON.parse(fs.readFileSync(fullPath, "utf8")) as SchemaObject;
      this.byName.set(name, parsed);
      if (typeof parsed.$id === "string") {
        this.byId.set(parsed.$id, parsed);
      }
    }
  }

  schemaNames(): string[] {
    return [...this.byName.keys()];
  }

  validateSchema(schemaName: string, value: unknown, instancePath = "$"): ValidationError[] {
    const root = this.byName.get(schemaName);
    if (!root) return [{ path: instancePath, message: `unknown schema ${schemaName}` }];
    return this.validateNode(root, root, value, instancePath);
  }

  validateRef(ref: string, value: unknown, instancePath = "$"): ValidationError[] {
    const resolved = this.resolveRef(ref, undefined);
    if (!resolved) return [{ path: instancePath, message: `unresolved schema ref ${ref}` }];
    return this.validateNode(resolved.schema, resolved.root, value, instancePath);
  }

  validateHttpResponse(method: string, pathname: string, status: number, body: unknown): ValidationError[] {
    const normalizedPath = stripReaderPrefix(pathname);

    if (status >= 400) {
      return this.validateErrorBody(body);
    }
    if (status === 204) {
      return [];
    }

    if (method === "GET" && normalizedPath === "/v1/health") {
      return this.validateHealth(body);
    }
    if (method === "POST" && normalizedPath === "/v1/pairing/tokens") {
      return this.validatePairingToken(body);
    }
    if (method === "POST" && normalizedPath === "/v1/pairing/redeem") {
      return this.validateRedeem(body);
    }
    if (method === "GET" && normalizedPath === "/v1/devices") {
      return this.validateDevices(body);
    }
    if (method === "GET" && normalizedPath === "/v1/books") {
      return this.validateBooksList(body);
    }
    if (method === "POST" && (normalizedPath === "/v1/books" || normalizedPath === "/v1/books/register")) {
      return this.validateRegisterBook(body);
    }
    if (method === "POST" && normalizedPath === "/v1/changes") {
      return this.validatePushResponse(body);
    }
    if (method === "GET" && normalizedPath === "/v1/changes") {
      return this.validatePullResponse(body);
    }
    if (method === "GET" && normalizedPath === "/v1/conflicts") {
      return this.validateConflictsList(body);
    }
    if (method === "POST" && /^\/v1\/conflicts\/[^/]+\/resolve$/.test(normalizedPath)) {
      return this.validateResolveResponse(body);
    }
    if (method === "PUT" && /^\/v1\/blobs\/[0-9a-f]{64}$/.test(normalizedPath)) {
      return this.validateBlobPutResponse(body);
    }

    return [{ path: "$", message: `no response validator registered for ${method} ${normalizedPath} (${status})` }];
  }

  private resolveRef(ref: string, currentRoot?: SchemaObject): { schema: SchemaObject; root: SchemaObject } | null {
    const hashIndex = ref.indexOf("#");
    const targetDoc = hashIndex >= 0 ? ref.slice(0, hashIndex) : ref;
    const fragment = hashIndex >= 0 ? ref.slice(hashIndex + 1) : "";

    let root: SchemaObject | undefined;
    if (targetDoc === "") {
      root = currentRoot;
    } else {
      const base = path.basename(targetDoc);
      root = this.byId.get(targetDoc) ?? this.byName.get(targetDoc) ?? this.byName.get(base);
    }
    if (!root) return null;
    const schema = resolvePointer(root, fragment);
    if (!schema) return null;
    return { schema, root };
  }

  private validateNode(schema: SchemaObject, root: SchemaObject, value: unknown, instancePath: string): ValidationError[] {
    const errors: ValidationError[] = [];

    if (schema.$ref) {
      const resolved = this.resolveRef(schema.$ref, root);
      if (!resolved) {
        errors.push({ path: instancePath, message: `unresolved $ref ${schema.$ref}` });
      } else {
        errors.push(...this.validateNode(resolved.schema, resolved.root, value, instancePath));
      }
    }

    if (schema.type !== undefined) {
      const types = Array.isArray(schema.type) ? schema.type : [schema.type];
      if (!types.some((expected) => matchesSingleType(value, expected))) {
        errors.push({ path: instancePath, message: `expected type ${types.join("|")}, got ${describeType(value)}` });
        return errors;
      }
    }

    if ("const" in schema && !deepEqual(value, schema.const)) {
      errors.push({ path: instancePath, message: `expected const ${JSON.stringify(schema.const)}` });
    }

    if (schema.enum !== undefined && !schema.enum.some((allowed) => deepEqual(value, allowed))) {
      errors.push({ path: instancePath, message: `value ${JSON.stringify(value)} not in enum` });
    }

    if (typeof value === "string") {
      const length = [...value].length;
      if (schema.minLength !== undefined && length < schema.minLength) {
        errors.push({ path: instancePath, message: `string length ${length} < minLength ${schema.minLength}` });
      }
      if (schema.maxLength !== undefined && length > schema.maxLength) {
        errors.push({ path: instancePath, message: `string length ${length} > maxLength ${schema.maxLength}` });
      }
      if (schema.pattern !== undefined) {
        const regex = new RegExp(schema.pattern, "u");
        if (!regex.test(value)) {
          errors.push({ path: instancePath, message: `string does not match pattern ${schema.pattern}` });
        }
      }
    }

    if (typeof value === "number") {
      if (schema.minimum !== undefined && value < schema.minimum) {
        errors.push({ path: instancePath, message: `number ${value} < minimum ${schema.minimum}` });
      }
      if (schema.maximum !== undefined && value > schema.maximum) {
        errors.push({ path: instancePath, message: `number ${value} > maximum ${schema.maximum}` });
      }
    }

    if (Array.isArray(value)) {
      if (schema.minItems !== undefined && value.length < schema.minItems) {
        errors.push({ path: instancePath, message: `array length ${value.length} < minItems ${schema.minItems}` });
      }
      if (schema.maxItems !== undefined && value.length > schema.maxItems) {
        errors.push({ path: instancePath, message: `array length ${value.length} > maxItems ${schema.maxItems}` });
      }
      if (schema.items) {
        for (let index = 0; index < value.length; index += 1) {
          errors.push(...this.validateNode(schema.items, root, value[index], `${instancePath}[${index}]`));
        }
      }
    }

    if (isPlainObject(value)) {
      if (schema.required) {
        for (const key of schema.required) {
          if (!Object.prototype.hasOwnProperty.call(value, key)) {
            errors.push({ path: `${instancePath}.${key}`, message: `missing required property "${key}"` });
          }
        }
      }
      const properties = schema.properties ?? {};
      for (const [key, propValue] of Object.entries(value)) {
        if (Object.prototype.hasOwnProperty.call(properties, key)) {
          errors.push(...this.validateNode(properties[key], root, propValue, `${instancePath}.${key}`));
        } else if (schema.additionalProperties === false) {
          errors.push({ path: `${instancePath}.${key}`, message: `additional property "${key}" is not allowed` });
        } else if (isPlainObject(schema.additionalProperties)) {
          errors.push(...this.validateNode(schema.additionalProperties, root, propValue, `${instancePath}.${key}`));
        }
      }
    }

    if (schema.allOf) {
      for (const sub of schema.allOf) {
        errors.push(...this.validateNode(sub, root, value, instancePath));
      }
    }

    if (schema.anyOf) {
      const branches = schema.anyOf.map((sub) => this.validateNode(sub, root, value, instancePath));
      if (!branches.some((branch) => branch.length === 0)) {
        errors.push({ path: instancePath, message: `value matched none of anyOf branches (${branches[0]?.[0]?.message ?? "invalid"})` });
      }
    }

    if (schema.oneOf) {
      const passing = schema.oneOf.filter((sub) => this.validateNode(sub, root, value, instancePath).length === 0).length;
      if (passing !== 1) {
        errors.push({ path: instancePath, message: `expected value to match exactly 1 oneOf branch, matched ${passing}` });
      }
    }

    if (schema.if) {
      const matched = this.validateNode(schema.if, root, value, instancePath).length === 0;
      if (matched && schema.then) {
        errors.push(...this.validateNode(schema.then, root, value, instancePath));
      } else if (!matched && schema.else) {
        errors.push(...this.validateNode(schema.else, root, value, instancePath));
      }
    }

    return errors;
  }

  private validateErrorBody(body: unknown): ValidationError[] {
    if (!isPlainObject(body) || !isPlainObject(body.error)) {
      return [{ path: "$", message: "error response must contain an error object" }];
    }
    const errors: ValidationError[] = [];
    const { code, message } = body.error;
    if (typeof code !== "string" || !KNOWN_ERROR_CODES.has(code)) {
      errors.push({ path: "$.error.code", message: `unknown error code ${JSON.stringify(code)}` });
    }
    if (typeof message !== "string") {
      errors.push({ path: "$.error.message", message: "error.message must be a string" });
    }
    return errors;
  }

  private validateHealth(body: unknown): ValidationError[] {
    return this.validateInline(
      {
        type: "object",
        additionalProperties: false,
        required: ["ok", "serverId", "serverVersion", "protocol", "seq"],
        properties: {
          ok: { type: "boolean" },
          serverId: { type: "string", minLength: 1 },
          serverVersion: { type: "string" },
          protocol: { type: "integer", minimum: 1 },
          seq: { type: "integer", minimum: 0 },
        },
      },
      body,
    );
  }

  private validatePairingToken(body: unknown): ValidationError[] {
    return this.validateInline(
      {
        type: "object",
        additionalProperties: false,
        required: ["token", "expiresAt", "qr"],
        properties: {
          token: { type: "string", minLength: 1 },
          expiresAt: { type: "string", minLength: 1 },
          qr: { type: "string", pattern: "^readersync://pair\\?" },
        },
      },
      body,
    );
  }

  private validateRedeem(body: unknown): ValidationError[] {
    return this.validateInline(
      {
        type: "object",
        additionalProperties: false,
        required: ["deviceId", "credential", "serverId", "kind"],
        properties: {
          deviceId: { type: "string", minLength: 1 },
          credential: { type: "string", minLength: 1 },
          serverId: { type: "string", minLength: 1 },
          kind: { enum: ["mac", "phone"] },
        },
      },
      body,
    );
  }

  private validateDevices(body: unknown): ValidationError[] {
    return this.validateInline(
      {
        type: "object",
        additionalProperties: false,
        required: ["devices"],
        properties: {
          devices: {
            type: "array",
            items: {
              type: "object",
              additionalProperties: false,
              required: ["deviceId", "name", "platform", "kind", "createdAt", "revoked"],
              properties: {
                deviceId: { type: "string", minLength: 1 },
                name: { type: "string" },
                platform: { type: "string" },
                kind: { enum: ["mac", "phone"] },
                createdAt: { type: "string", minLength: 1 },
                lastSeenAt: { type: ["string", "null"] },
                revoked: { type: "boolean" },
              },
            },
          },
        },
      },
      body,
    );
  }

  private validateBooksList(body: unknown): ValidationError[] {
    if (!isPlainObject(body) || !Array.isArray(body.books)) {
      return [{ path: "$.books", message: "books must be an array" }];
    }
    const errors: ValidationError[] = [];
    for (let index = 0; index < body.books.length; index += 1) {
      errors.push(...this.validateBookListItem(body.books[index], `$.books[${index}]`));
    }
    return errors;
  }

  private validateBookListItem(item: unknown, instancePath: string): ValidationError[] {
    return this.validateInline(
      {
        type: "object",
        additionalProperties: false,
        required: ["bookId", "title", "filename", "format", "sha256", "size", "hasBlob", "files", "version", "seq"],
        properties: {
          bookId: { $ref: "common.schema.json#/$defs/fingerprint" },
          title: { type: "string" },
          filename: { type: "string" },
          format: { enum: ["pdf", "epub"] },
          docId: { type: ["string", "null"] },
          sha256: { $ref: "common.schema.json#/$defs/sha256" },
          size: { type: "integer", minimum: 0 },
          hasBlob: { type: "boolean" },
          files: {
            type: "array",
            items: {
              type: "object",
              additionalProperties: false,
              required: ["sha256", "size", "hasBlob"],
              properties: {
                sha256: { $ref: "common.schema.json#/$defs/sha256" },
                size: { type: "integer", minimum: 0 },
                hasBlob: { type: "boolean" },
              },
            },
          },
          version: { type: "integer", minimum: 1 },
          seq: { type: "integer", minimum: 1 },
        },
      },
      item,
      instancePath,
    );
  }

  private validateRegisterBook(body: unknown): ValidationError[] {
    return this.validateInline(
      {
        type: "object",
        additionalProperties: false,
        required: ["status", "bookId", "book"],
        properties: {
          status: { enum: ["created", "attached", "existing"] },
          bookId: { $ref: "common.schema.json#/$defs/fingerprint" },
          book: { $ref: "envelope.schema.json" },
        },
      },
      body,
    );
  }

  private validatePushResponse(body: unknown): ValidationError[] {
    const errors = this.validateInline(
      {
        type: "object",
        additionalProperties: false,
        required: ["batchId", "seq", "results"],
        properties: {
          batchId: { type: "string", minLength: 1 },
          seq: { type: "integer", minimum: 0 },
          results: {
            type: "array",
            items: {
              type: "object",
              additionalProperties: false,
              required: ["changeId", "status"],
              properties: {
                changeId: { type: "string", minLength: 1 },
                status: { enum: ["applied", "noop", "conflict", "rejected"] },
                version: { type: "integer", minimum: 1 },
                seq: { type: "integer", minimum: 1 },
                conflictId: { type: "string", minLength: 1 },
                error: {
                  type: "object",
                  additionalProperties: false,
                  required: ["code", "message"],
                  properties: {
                    code: { type: "string", minLength: 1 },
                    message: { type: "string" },
                  },
                },
              },
            },
          },
        },
      },
      body,
    );
    return errors;
  }

  private validatePullResponse(body: unknown): ValidationError[] {
    return this.validateInline(
      {
        type: "object",
        additionalProperties: false,
        required: ["changes", "cursor", "hasMore", "serverId"],
        properties: {
          changes: {
            type: "array",
            items: { $ref: "envelope.schema.json" },
          },
          cursor: { type: "integer", minimum: 0 },
          hasMore: { type: "boolean" },
          serverId: { type: "string", minLength: 1 },
        },
      },
      body,
    );
  }

  private validateConflictsList(body: unknown): ValidationError[] {
    return this.validateInline(
      {
        type: "object",
        additionalProperties: false,
        required: ["conflicts"],
        properties: {
          conflicts: {
            type: "array",
            items: { $ref: "conflict.schema.json" },
          },
        },
      },
      body,
    );
  }

  private validateResolveResponse(body: unknown): ValidationError[] {
    return this.validateInline(
      {
        type: "object",
        additionalProperties: false,
        required: ["status", "version", "seq"],
        properties: {
          status: { const: "applied" },
          version: { type: "integer", minimum: 1 },
          seq: { type: "integer", minimum: 1 },
        },
      },
      body,
    );
  }

  private validateBlobPutResponse(body: unknown): ValidationError[] {
    if (body === undefined || body === null) return [];
    return this.validateInline(
      {
        type: "object",
        additionalProperties: false,
        required: ["ok", "sha256"],
        properties: {
          ok: { type: "boolean" },
          sha256: { $ref: "common.schema.json#/$defs/sha256" },
        },
      },
      body,
    );
  }

  private validateInline(schema: SchemaObject, value: unknown, instancePath = "$"): ValidationError[] {
    return this.validateNode(schema, schema, value, instancePath);
  }
}

function describeType(value: unknown): string {
  if (value === null) return "null";
  if (Array.isArray(value)) return "array";
  return typeof value;
}
