/**
 * Pure TypeScript RFC 8032 Ed25519 signature verification + FIPS 180-4 SHA-512.
 * Verification-only: the phone never signs manifests, so zero secret key math runs here.
 * Compatible with signatures produced by Apple CryptoKit (`Scripts/sign-manifest.swift`).
 */

const MASK64 = 0xffffffffffffffffn;

const SHA512_K: readonly bigint[] = [
  0x428a2f98d728ae22n, 0x7137449123ef65cdn, 0xb5c0fbcfec4d3b2fn, 0xe9b5dba58189dbbcn,
  0x3956c25bf348b538n, 0x59f111f1b605d019n, 0x923f82a4af194f9bn, 0xab1c5ed5da6d8118n,
  0xd807aa98a3030242n, 0x12835b0145706fben, 0x243185be4ee4b28cn, 0x550c7dc3d5ffb4e2n,
  0x72be5d74f27b896fn, 0x80deb1fe3b1696b1n, 0x9bdc06a725c71235n, 0xc19bf174cf692694n,
  0xe49b69c19ef14ad2n, 0xefbe4786384f25e3n, 0x0fc19dc68b8cd5b5n, 0x240ca1cc77ac9c65n,
  0x2de92c6f592b0275n, 0x4a7484aa6ea6e483n, 0x5cb0a9dcbd41fbd4n, 0x76f988da831153b5n,
  0x983e5152ee66dfabn, 0xa831c66d2db43210n, 0xb00327c898fb213fn, 0xbf597fc7beef0ee4n,
  0xc6e00bf33da88fc2n, 0xd5a79147930aa725n, 0x06ca6351e003826fn, 0x142929670a0e6e70n,
  0x27b70a8546d22ffcn, 0x2e1b21385c26c926n, 0x4d2c6dfc5ac42aedn, 0x53380d139d95b3dfn,
  0x650a73548baf63den, 0x766a0abb3c77b2a8n, 0x81c2c92e47edaee6n, 0x92722c851482353bn,
  0xa2bfe8a14cf10364n, 0xa81a664bbc423001n, 0xc24b8b70d0f89791n, 0xc76c51a30654be30n,
  0xd192e819d6ef5218n, 0xd69906245565a910n, 0xf40e35855771202an, 0x106aa07032bbd1b8n,
  0x19a4c116b8d2d0c8n, 0x1e376c085141ab53n, 0x2748774cdf8eeb99n, 0x34b0bcb5e19b48a8n,
  0x391c0cb3c5c95a63n, 0x4ed8aa4ae3418acbn, 0x5b9cca4f7763e373n, 0x682e6ff3d6b2b8a3n,
  0x748f82ee5defb2fcn, 0x78a5636f43172f60n, 0x84c87814a1f0ab72n, 0x8cc702081a6439ecn,
  0x90befffa23631e28n, 0xa4506cebde82bde9n, 0xbef9a3f7b2c67915n, 0xc67178f2e372532bn,
  0xca273eceea26619cn, 0xd186b8c721c0c207n, 0xeada7dd6cde0eb1en, 0xf57d4f7fee6ed178n,
  0x06f067aa72176fban, 0x0a637dc5a2c898a6n, 0x113f9804bef90daen, 0x1b710b35131c471bn,
  0x28db77f523047d84n, 0x32caab7b40c72493n, 0x3c9ebe0a15c9bebcn, 0x431d67c49c100d4cn,
  0x4cc5d4becb3e42b6n, 0x597f299cfc657e2an, 0x5fcb6fab3ad6faecn, 0x6c44198c4a475817n,
];

const SHA512_IV: readonly bigint[] = [
  0x6a09e667f3bcc908n, 0xbb67ae8584caa73bn, 0x3c6ef372fe94f82bn, 0xa54ff53a5f1d36f1n,
  0x510e527fade682d1n, 0x9b05688c2b3e6c1fn, 0x1f83d9abfb41bd6bn, 0x5be0cd19137e2179n,
];

function rotr64(x: bigint, n: bigint): bigint {
  return ((x >> n) | (x << (64n - n))) & MASK64;
}

/** FIPS 180-4 SHA-512 returning a 64-byte digest. */
export function sha512(message: Uint8Array): Uint8Array {
  const bitLen = BigInt(message.length) * 8n;
  const padZeroBytes = (112 - ((message.length + 1) % 128) + 128) % 128;
  const padded = new Uint8Array(message.length + 1 + padZeroBytes + 16);
  padded.set(message);
  padded[message.length] = 0x80;
  let len = bitLen;
  for (let i = padded.length - 1; i >= padded.length - 16; i--) {
    padded[i] = Number(len & 0xffn);
    len >>= 8n;
  }

  let [h0, h1, h2, h3, h4, h5, h6, h7] = SHA512_IV;
  const w = new Array<bigint>(80);

  for (let offset = 0; offset < padded.length; offset += 128) {
    for (let i = 0; i < 16; i++) {
      let word = 0n;
      const base = offset + i * 8;
      for (let b = 0; b < 8; b++) {
        word = (word << 8n) | BigInt(padded[base + b]);
      }
      w[i] = word;
    }
    for (let i = 16; i < 80; i++) {
      const s0 = rotr64(w[i - 15], 1n) ^ rotr64(w[i - 15], 8n) ^ (w[i - 15] >> 7n);
      const s1 = rotr64(w[i - 2], 19n) ^ rotr64(w[i - 2], 61n) ^ (w[i - 2] >> 6n);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & MASK64;
    }

    let a = h0;
    let b = h1;
    let c = h2;
    let d = h3;
    let e = h4;
    let f = h5;
    let g = h6;
    let h = h7;

    for (let i = 0; i < 80; i++) {
      const S1 = rotr64(e, 14n) ^ rotr64(e, 18n) ^ rotr64(e, 41n);
      const ch = (e & f) ^ ((~e & MASK64) & g);
      const temp1 = (h + S1 + ch + SHA512_K[i] + w[i]) & MASK64;
      const S0 = rotr64(a, 28n) ^ rotr64(a, 34n) ^ rotr64(a, 39n);
      const maj = (a & b) ^ (a & c) ^ (b & c);
      const temp2 = (S0 + maj) & MASK64;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & MASK64;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & MASK64;
    }

    h0 = (h0 + a) & MASK64;
    h1 = (h1 + b) & MASK64;
    h2 = (h2 + c) & MASK64;
    h3 = (h3 + d) & MASK64;
    h4 = (h4 + e) & MASK64;
    h5 = (h5 + f) & MASK64;
    h6 = (h6 + g) & MASK64;
    h7 = (h7 + h) & MASK64;
  }

  const out = new Uint8Array(64);
  const words = [h0, h1, h2, h3, h4, h5, h6, h7];
  for (let i = 0; i < 8; i++) {
    let word = words[i];
    for (let b = 7; b >= 0; b--) {
      out[i * 8 + b] = Number(word & 0xffn);
      word >>= 8n;
    }
  }
  return out;
}

const P = (1n << 255n) - 19n;
const L = (1n << 252n) + 27742317777372353535851937790883648493n;

function mod(a: bigint, m: bigint = P): bigint {
  const r = a % m;
  return r >= 0n ? r : r + m;
}

function modPow(base: bigint, exp: bigint, m: bigint = P): bigint {
  let result = 1n;
  let b = mod(base, m);
  let e = exp;
  while (e > 0n) {
    if ((e & 1n) === 1n) result = (result * b) % m;
    b = (b * b) % m;
    e >>= 1n;
  }
  return result;
}

function modInv(a: bigint): bigint {
  return modPow(a, P - 2n, P);
}

const D = mod(-121665n * modInv(121666n));
const D2 = mod(2n * D);
const SQRT_M1 = modPow(2n, (P - 1n) / 4n);
const BASE_Y = mod(4n * modInv(5n));
const BASE_X = 15112221349535400772501151409588531511454012693041857206046113283949847762202n;

interface ExtPoint {
  readonly x: bigint;
  readonly y: bigint;
  readonly z: bigint;
  readonly t: bigint;
}

const IDENTITY: ExtPoint = { x: 0n, y: 1n, z: 1n, t: 0n };
const BASE_POINT: ExtPoint = { x: BASE_X, y: BASE_Y, z: 1n, t: mod(BASE_X * BASE_Y) };

function pointAdd(p: ExtPoint, q: ExtPoint): ExtPoint {
  const a = mod((p.y - p.x) * (q.y - q.x));
  const b = mod((p.y + p.x) * (q.y + q.x));
  const c = mod(p.t * D2 * q.t);
  const d = mod(2n * p.z * q.z);
  const e = mod(b - a);
  const f = mod(d - c);
  const g = mod(d + c);
  const h = mod(b + a);
  return {
    x: mod(e * f),
    y: mod(g * h),
    z: mod(f * g),
    t: mod(e * h),
  };
}

function pointDouble(p: ExtPoint): ExtPoint {
  const a = mod(p.x * p.x);
  const b = mod(p.y * p.y);
  const c = mod(2n * p.z * p.z);
  const h = mod(a + b);
  const e = mod(h - mod((p.x + p.y) * (p.x + p.y)));
  const g = mod(a - b);
  const f = mod(c + g);
  return {
    x: mod(e * f),
    y: mod(g * h),
    z: mod(f * g),
    t: mod(e * h),
  };
}

function scalarMul(point: ExtPoint, scalar: bigint): ExtPoint {
  let acc = IDENTITY;
  let addend = point;
  let k = scalar;
  while (k > 0n) {
    if ((k & 1n) === 1n) acc = pointAdd(acc, addend);
    addend = pointDouble(addend);
    k >>= 1n;
  }
  return acc;
}

function pointEqual(p: ExtPoint, q: ExtPoint): boolean {
  return mod(p.x * q.z) === mod(q.x * p.z) && mod(p.y * q.z) === mod(q.y * p.z);
}

function leBytesToBigInt(bytes: Uint8Array): bigint {
  let value = 0n;
  for (let i = bytes.length - 1; i >= 0; i--) {
    value = (value << 8n) | BigInt(bytes[i]);
  }
  return value;
}

function decodePoint(bytes: Uint8Array): ExtPoint | null {
  if (bytes.length !== 32) return null;
  const copy = new Uint8Array(bytes);
  const xSign = (copy[31] >> 7) & 1;
  copy[31] &= 0x7f;
  const y = leBytesToBigInt(copy);
  if (y >= P) return null;

  const y2 = mod(y * y);
  const u = mod(y2 - 1n);
  const v = mod(D * y2 + 1n);
  const v3 = mod(v * v * v);
  const v7 = mod(v3 * v3 * v);
  let x = mod(u * v3 * modPow(mod(u * v7), (P - 5n) / 8n));

  const check = mod(v * x * x);
  if (check === u) {
    // valid square root
  } else if (check === mod(-u)) {
    x = mod(x * SQRT_M1);
  } else {
    return null;
  }

  if (x === 0n && xSign === 1) return null;
  if ((x & 1n) !== BigInt(xSign)) x = P - x;

  return { x, y, z: 1n, t: mod(x * y) };
}

/**
 * Verifies an RFC 8032 Ed25519 signature.
 * Enforces canonical S < L and strict point decoding.
 */
export function verifyEd25519(
  message: Uint8Array,
  signature: Uint8Array,
  publicKey: Uint8Array,
): boolean {
  if (publicKey.length !== 32 || signature.length !== 64) return false;
  const aPoint = decodePoint(publicKey);
  if (!aPoint) return false;
  const rBytes = signature.subarray(0, 32);
  const rPoint = decodePoint(rBytes);
  if (!rPoint) return false;

  const s = leBytesToBigInt(signature.subarray(32, 64));
  if (s >= L) return false;

  const digestInput = new Uint8Array(64 + message.length);
  digestInput.set(rBytes, 0);
  digestInput.set(publicKey, 32);
  digestInput.set(message, 64);
  const k = mod(leBytesToBigInt(sha512(digestInput)), L);

  const lhs = scalarMul(BASE_POINT, s);
  const rhs = pointAdd(rPoint, scalarMul(aPoint, k));
  return pointEqual(lhs, rhs);
}

const B64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
const B64_TABLE = new Int8Array(128).fill(-1);
for (let i = 0; i < B64_ALPHABET.length; i++) {
  B64_TABLE[B64_ALPHABET.charCodeAt(i)] = i;
}

/** Strict RFC 4648 base64 decoder that works identically on Hermes and Node. */
export function decodeBase64(input: string): Uint8Array | null {
  const clean = input.replace(/\s+/g, "");
  if (clean.length === 0 || clean.length % 4 !== 0) return null;
  const pad = clean.endsWith("==") ? 2 : clean.endsWith("=") ? 1 : 0;
  const out = new Uint8Array((clean.length / 4) * 3 - pad);
  let outIndex = 0;

  for (let i = 0; i < clean.length; i += 4) {
    const c0 = clean.charCodeAt(i);
    const c1 = clean.charCodeAt(i + 1);
    const c2 = clean.charCodeAt(i + 2);
    const c3 = clean.charCodeAt(i + 3);
    const isLast = i + 4 === clean.length;

    const v0 = c0 < 128 ? B64_TABLE[c0] : -1;
    const v1 = c1 < 128 ? B64_TABLE[c1] : -1;
    if (v0 < 0 || v1 < 0) return null;

    const pad2 = isLast && c2 === 61 && c3 === 61;
    const pad1 = isLast && c2 !== 61 && c3 === 61;
    const v2 = pad2 ? 0 : c2 < 128 ? B64_TABLE[c2] : -1;
    const v3 = pad2 || pad1 ? 0 : c3 < 128 ? B64_TABLE[c3] : -1;
    if (v2 < 0 || v3 < 0) return null;

    const triple = (v0 << 18) | (v1 << 12) | (v2 << 6) | v3;
    out[outIndex++] = (triple >> 16) & 0xff;
    if (!pad2) out[outIndex++] = (triple >> 8) & 0xff;
    if (!pad2 && !pad1) out[outIndex++] = triple & 0xff;
  }

  return out;
}
