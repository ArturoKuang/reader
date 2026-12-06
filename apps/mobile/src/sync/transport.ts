import { joinBase } from "./pairing";
import type {
  BooksResponse,
  ConflictsResponse,
  DevicesResponse,
  HealthResponse,
  PullResponse,
  PushRequest,
  PushResponse,
  RedeemRequest,
  RedeemResponse,
  RegisterBookRequest,
  RegisterBookResponse,
} from "./wire";

const UPLOAD_CHUNK_BYTES = 4 * 1024 * 1024;
const MAX_UPLOAD_ROUNDS = 10_000;

export class SyncNetworkError extends Error {
  constructor(message = "network unavailable") {
    super(message);
    this.name = "SyncNetworkError";
  }
}

export class SyncApiError extends Error {
  readonly status: number;
  readonly code: string;

  constructor(status: number, code: string, message: string) {
    super(message);
    this.name = "SyncApiError";
    this.status = status;
    this.code = code;
  }
}

/** PUT 409 that a fresh HEAD did not clear: another upload of this blob holds the server's lock. */
export class UploadBusyError extends SyncApiError {
  constructor() {
    super(409, "upload_offset_mismatch", "another upload of this book is in progress");
    this.name = "UploadBusyError";
  }
}

export interface BlobPart {
  status: number;
  body: Uint8Array;
  etag: string | null;
  contentRange: string | null;
}

export interface SyncTransport {
  health(): Promise<HealthResponse>;
  redeem(body: RedeemRequest): Promise<RedeemResponse>;
  devices(): Promise<DevicesResponse>;
  push(body: PushRequest): Promise<PushResponse>;
  pull(since: number, limit: number): Promise<PullResponse>;
  registerBook(body: RegisterBookRequest): Promise<RegisterBookResponse>;
  books(): Promise<BooksResponse>;
  conflicts(bookId?: string): Promise<ConflictsResponse>;
  blob(sha256: string, range?: { start: number; end: number }, ifRange?: string): Promise<BlobPart>;
  /** PUT the blob from `offset` (the server's Upload-Offset) in resumable chunks (spec §5.7). */
  uploadBlob(sha256: string, bytes: Uint8Array, offset?: number): Promise<void>;
  /** HEAD `/v1/blobs/{sha256}`: 200 is a complete blob, 404 carries `Upload-Offset`. */
  headBlob(sha256: string): Promise<{ complete: boolean; offset: number }>;
}

export interface HttpTransportOptions {
  /** QR base URL, for example `https://arturos-mac-mini.tail8dc761.ts.net/v1/reader`. */
  baseUrl: () => string | null;
  credential: () => string | null;
  fetchImpl?: typeof fetch;
}

/**
 * `fetch` against the origin from the pairing QR. There is no built-in host or port.
 */
export class HttpTransport implements SyncTransport {
  constructor(private readonly options: HttpTransportOptions) {}

  health(): Promise<HealthResponse> {
    return this.json("GET", "/v1/health");
  }

  redeem(body: RedeemRequest): Promise<RedeemResponse> {
    return this.json("POST", "/v1/pairing/redeem", body, false);
  }

  devices(): Promise<DevicesResponse> {
    return this.json("GET", "/v1/devices");
  }

  push(body: PushRequest): Promise<PushResponse> {
    return this.json("POST", "/v1/changes", body);
  }

  pull(since: number, limit: number): Promise<PullResponse> {
    return this.json("GET", `/v1/changes?since=${since}&limit=${limit}`);
  }

  registerBook(body: RegisterBookRequest): Promise<RegisterBookResponse> {
    return this.json("POST", "/v1/books", body);
  }

  books(): Promise<BooksResponse> {
    return this.json("GET", "/v1/books");
  }

  conflicts(bookId?: string): Promise<ConflictsResponse> {
    const query = bookId ? `?bookId=${encodeURIComponent(bookId)}` : "";
    return this.json("GET", `/v1/conflicts${query}`);
  }

  async uploadBlob(sha256: string, bytes: Uint8Array, offset = 0): Promise<void> {
    let start = offset;
    let reheaded = false;
    // Each chunk is a Content-Range resume, so a killed app picks up at the server's Upload-Offset.
    for (let round = 0; round < MAX_UPLOAD_ROUNDS; round += 1) {
      const whole = start === 0 && bytes.byteLength <= UPLOAD_CHUNK_BYTES;
      const end = whole ? bytes.byteLength : Math.min(bytes.byteLength, start + UPLOAD_CHUNK_BYTES);
      const headers = new Headers();
      headers.set("content-type", "application/octet-stream");
      if (!whole) headers.set("content-range", `bytes ${start}-${end - 1}/${bytes.byteLength}`);
      const body = whole ? bytes : bytes.subarray(start, end);
      const response = await this.send("PUT", `/v1/blobs/${sha256}`, undefined, headers, true, body);
      if (response.status === 200 || response.status === 201) return;
      if (response.status === 409) {
        // Offset mismatch or another uploader holds the lock (spec §5.7). Ask the server once for
        // the true offset; a second 409 means the lock is still held, so stop and let the next sync retry.
        if (reheaded) throw new UploadBusyError();
        reheaded = true;
        const head = await this.headBlob(sha256);
        if (head.complete) return;
        if (head.offset > bytes.byteLength) await this.raise(response);
        start = head.offset;
        continue;
      }
      const next = Number(response.headers.get("upload-offset"));
      if (response.status !== 202 || !Number.isFinite(next) || next <= start || next > bytes.byteLength) {
        await this.raise(response);
      }
      start = next;
      reheaded = false;
    }
    throw new SyncApiError(500, "upload_stalled", "the upload did not finish");
  }

  async headBlob(sha256: string): Promise<{ complete: boolean; offset: number }> {
    const response = await this.send("HEAD", `/v1/blobs/${sha256}`, undefined, new Headers());
    if (response.status === 200) return { complete: true, offset: 0 };
    if (response.status === 404) {
      const offset = Number(response.headers.get("upload-offset") ?? "0");
      return { complete: false, offset: Number.isFinite(offset) ? offset : 0 };
    }
    throw new SyncApiError(response.status, response.status === 401 ? "unauthorized" : "bad_request", response.statusText || "HEAD failed");
  }

  async blob(sha256: string, range?: { start: number; end: number }, ifRange?: string): Promise<BlobPart> {
    const headers = new Headers();
    if (range) headers.set("range", `bytes=${range.start}-${range.end}`);
    if (ifRange) headers.set("if-range", ifRange);
    const response = await this.send("GET", `/v1/blobs/${sha256}`, undefined, headers);
    if (!response.ok && response.status !== 206) await this.raise(response);
    const buffer = new Uint8Array(await response.arrayBuffer());
    return {
      status: response.status,
      body: buffer,
      etag: response.headers.get("etag"),
      contentRange: response.headers.get("content-range"),
    };
  }

  private async json<T>(method: string, path: string, body?: unknown, authorize = true): Promise<T> {
    const response = await this.send(method, path, body, new Headers(), authorize);
    if (!response.ok) await this.raise(response);
    return (await response.json()) as T;
  }

  private async send(
    method: string,
    path: string,
    body: unknown,
    headers: Headers,
    authorize = true,
    raw?: Uint8Array,
  ): Promise<Response> {
    const baseUrl = this.options.baseUrl();
    if (!baseUrl) throw new SyncNetworkError("not paired");
    if (authorize) {
      const credential = this.options.credential();
      if (credential) headers.set("authorization", `Bearer ${credential}`);
    }
    let payload: BodyInit | undefined;
    if (raw) {
      const copy = new Uint8Array(raw.byteLength);
      copy.set(raw);
      payload = copy.buffer;
    } else if (body !== undefined) {
      headers.set("content-type", "application/json");
      payload = JSON.stringify(body);
    }
    try {
      const fetchImpl = this.options.fetchImpl ?? fetch;
      return await fetchImpl(joinBase(baseUrl, path), {
        method,
        headers,
        body: payload,
      });
    } catch (error) {
      const message = error instanceof Error ? error.message : "network unavailable";
      throw new SyncNetworkError(message);
    }
  }

  private async raise(response: Response): Promise<never> {
    let code = "bad_request";
    let message = response.statusText || "request failed";
    try {
      const body = (await response.json()) as { error?: { code?: string; message?: string } };
      if (body.error?.code) code = body.error.code;
      if (body.error?.message) message = body.error.message;
    } catch {
      // non-JSON error body
    }
    throw new SyncApiError(response.status, code, message);
  }
}
