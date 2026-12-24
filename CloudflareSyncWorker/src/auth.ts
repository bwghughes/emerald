import type { Env } from "./types.ts";

const textEncoder = new TextEncoder();

export type AuthResult =
  | { ok: true }
  | { ok: false; status: 401 | 503; error: string; code: string };

/**
 * Extracts a Bearer token from an HTTP Authorization header.
 * Returns null if the header is missing, does not use the Bearer scheme, or has an empty token.
 */
export function extractBearerToken(authHeader: string | null): string | null {
  if (!authHeader) {
    return null;
  }
  const match = /^Bearer\s+(.+)$/i.exec(authHeader);
  if (!match) {
    return null;
  }
  const token = match[1];
  if (!token || token.trim().length === 0) {
    return null;
  }
  return token;
}

/**
 * Constant-time string comparison using Web Crypto SHA-256 digests so comparison
 * duration does not leak token content or token length.
 */
export async function constantTimeEqual(a: string, b: string): Promise<boolean> {
  const aBytes = textEncoder.encode(a);
  const bBytes = textEncoder.encode(b);

  const [aDigestBuf, bDigestBuf] = await Promise.all([
    crypto.subtle.digest("SHA-256", aBytes),
    crypto.subtle.digest("SHA-256", bBytes),
  ]);

  const aDigest = new Uint8Array(aDigestBuf);
  const bDigest = new Uint8Array(bDigestBuf);

  let diff = aBytes.byteLength ^ bBytes.byteLength;
  for (let i = 0; i < aDigest.byteLength; i++) {
    diff |= aDigest[i] ^ bDigest[i];
  }
  return diff === 0;
}

/**
 * Verifies Authorization: Bearer <EMERALD_SYNC_SECRET> using constant-time comparison.
 */
export async function verifyBearerAuth(
  request: Request,
  env: Env,
): Promise<AuthResult> {
  if (
    typeof env.EMERALD_SYNC_SECRET !== "string" ||
    env.EMERALD_SYNC_SECRET.length === 0
  ) {
    return {
      ok: false,
      status: 503,
      error: "Sync server secret is not configured",
      code: "SERVER_MISCONFIGURED",
    };
  }

  const token = extractBearerToken(request.headers.get("Authorization"));
  if (!token) {
    return {
      ok: false,
      status: 401,
      error: "Missing or invalid Authorization Bearer header",
      code: "UNAUTHORIZED",
    };
  }

  const valid = await constantTimeEqual(token, env.EMERALD_SYNC_SECRET);
  if (!valid) {
    return {
      ok: false,
      status: 401,
      error: "Invalid sync bearer token",
      code: "UNAUTHORIZED",
    };
  }

  return { ok: true };
}
