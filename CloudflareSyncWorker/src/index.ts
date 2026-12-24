import { verifyBearerAuth } from "./auth.ts";
import {
  cancelRelayJob,
  claimRelayJobs,
  completeRelayJob,
  enqueueRelayJob,
  getRelayJob,
  listRelayJobs,
  updateRelayJobProgress,
} from "./relay.ts";
import { getSyncStatus, pullSyncChanges, pushSyncChanges } from "./sync.ts";
import {
  SERVICE_NAME,
  SERVICE_VERSION,
  type Env,
  type ErrorResponse,
  type HealthResponse,
} from "./types.ts";
import {
  HttpError,
  parseJsonBody,
  validateCancelRelayJobRequest,
  validateClaimRelayJobsRequest,
  validateCompleteRelayJobRequest,
  validateEnqueueRelayJobRequest,
  validateListRelayJobsQuery,
  validateProgressRelayJobRequest,
  validatePullRequest,
  validatePushRequest,
} from "./validation.ts";

export type ClockFn = () => Date;

function buildCorsHeaders(env: Env): Record<string, string> {
  return {
    "Access-Control-Allow-Origin": env.ALLOWED_ORIGIN || "*",
    "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
    "Access-Control-Allow-Headers": "Authorization, Content-Type",
    "Access-Control-Max-Age": "86400",
  };
}

function jsonResponse(
  body: unknown,
  status: number,
  env: Env,
  extraHeaders?: Record<string, string>,
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      ...buildCorsHeaders(env),
      ...extraHeaders,
    },
  });
}

function errorResponse(
  status: number,
  code: string,
  error: string,
  env: Env,
  extraHeaders?: Record<string, string>,
): Response {
  const payload: ErrorResponse = { ok: false, error, code };
  return jsonResponse(payload, status, env, extraHeaders);
}

function normalizePathname(pathname: string): string {
  if (pathname.length > 1 && pathname.endsWith("/")) {
    return pathname.slice(0, -1);
  }
  return pathname;
}

function decodePathSegment(segment: string): string {
  try {
    return decodeURIComponent(segment);
  } catch {
    throw new HttpError(400, "INVALID_URL", "Invalid URL path encoding");
  }
}

export async function handleRequest(
  request: Request,
  env: Env,
  clock: ClockFn = () => new Date(),
): Promise<Response> {
  const method = request.method.toUpperCase();

  if (method === "OPTIONS") {
    return new Response(null, {
      status: 204,
      headers: buildCorsHeaders(env),
    });
  }

  let url: URL;
  let pathname: string;
  try {
    url = new URL(request.url);
    pathname = normalizePathname(url.pathname);
  } catch {
    return errorResponse(400, "INVALID_URL", "Invalid request URL", env);
  }

  const now = clock();
  const nowIso = now.toISOString();

  // Unauthenticated health endpoint
  if (pathname === "/v1/health") {
    if (method !== "GET") {
      return errorResponse(
        405,
        "METHOD_NOT_ALLOWED",
        "GET is required for /v1/health",
        env,
        { Allow: "GET, OPTIONS" },
      );
    }

    const body: HealthResponse = {
      ok: true,
      service: SERVICE_NAME,
      version: SERVICE_VERSION,
      serverTime: nowIso,
    };
    return jsonResponse(body, 200, env);
  }

  const isSyncRoute = pathname.startsWith("/v1/sync/");
  const isJobsRoute = pathname === "/v1/jobs" || pathname.startsWith("/v1/jobs/");

  // Authenticated /v1/sync/* and /v1/jobs* routes
  if (isSyncRoute || isJobsRoute) {
    const auth = await verifyBearerAuth(request, env);
    if (!auth.ok) {
      const extraHeaders =
        auth.status === 401
          ? { "WWW-Authenticate": 'Bearer realm="emerald-sync"' }
          : undefined;
      return errorResponse(auth.status, auth.code, auth.error, env, extraHeaders);
    }

    try {
      // --- Sync routes ---
      if (pathname === "/v1/sync/status") {
        if (method !== "GET") {
          return errorResponse(
            405,
            "METHOD_NOT_ALLOWED",
            "GET is required for /v1/sync/status",
            env,
            { Allow: "GET, OPTIONS" },
          );
        }
        const statusBody = await getSyncStatus(env.DB, nowIso);
        return jsonResponse(statusBody, 200, env);
      }

      if (pathname === "/v1/sync/pull") {
        if (method !== "POST") {
          return errorResponse(
            405,
            "METHOD_NOT_ALLOWED",
            "POST is required for /v1/sync/pull",
            env,
            { Allow: "POST, OPTIONS" },
          );
        }
        const rawBody = await parseJsonBody(request);
        const pullReq = validatePullRequest(rawBody);
        const pullBody = await pullSyncChanges(env.DB, pullReq, nowIso);
        return jsonResponse(pullBody, 200, env);
      }

      if (pathname === "/v1/sync/push") {
        if (method !== "POST") {
          return errorResponse(
            405,
            "METHOD_NOT_ALLOWED",
            "POST is required for /v1/sync/push",
            env,
            { Allow: "POST, OPTIONS" },
          );
        }
        const rawBody = await parseJsonBody(request);
        const pushReq = validatePushRequest(rawBody);
        const pushBody = await pushSyncChanges(env.DB, pushReq, nowIso);
        return jsonResponse(pushBody, 200, env);
      }

      // --- Relay job routes ---
      if (pathname === "/v1/jobs") {
        if (method !== "GET") {
          return errorResponse(
            405,
            "METHOD_NOT_ALLOWED",
            "GET is required for /v1/jobs",
            env,
            { Allow: "GET, OPTIONS" },
          );
        }
        const { status, limit } = validateListRelayJobsQuery(url);
        const listBody = await listRelayJobs(env.DB, status, limit, now);
        return jsonResponse(listBody, 200, env);
      }

      if (pathname === "/v1/jobs/enqueue") {
        if (method !== "POST") {
          return errorResponse(
            405,
            "METHOD_NOT_ALLOWED",
            "POST is required for /v1/jobs/enqueue",
            env,
            { Allow: "POST, OPTIONS" },
          );
        }
        const rawBody = await parseJsonBody(request);
        const enqueueReq = validateEnqueueRelayJobRequest(rawBody);
        const result = await enqueueRelayJob(env.DB, enqueueReq, now);
        return jsonResponse(result, 201, env);
      }

      if (pathname === "/v1/jobs/claim") {
        if (method !== "POST") {
          return errorResponse(
            405,
            "METHOD_NOT_ALLOWED",
            "POST is required for /v1/jobs/claim",
            env,
            { Allow: "POST, OPTIONS" },
          );
        }
        const rawBody = await parseJsonBody(request);
        const claimReq = validateClaimRelayJobsRequest(rawBody);
        const result = await claimRelayJobs(env.DB, claimReq, now);
        return jsonResponse(result, 200, env);
      }

      if (pathname.startsWith("/v1/jobs/")) {
        const rest = pathname.slice("/v1/jobs/".length);
        const segments = rest.split("/");

        if (segments.length === 1 && segments[0].length > 0) {
          const jobId = decodePathSegment(segments[0]);
          if (method !== "GET") {
            return errorResponse(
              405,
              "METHOD_NOT_ALLOWED",
              "GET is required for /v1/jobs/:id",
              env,
              { Allow: "GET, OPTIONS" },
            );
          }
          const result = await getRelayJob(env.DB, jobId, now);
          return jsonResponse(result, 200, env);
        }

        if (segments.length === 2 && segments[0].length > 0) {
          const jobId = decodePathSegment(segments[0]);
          const action = segments[1];

          if (action === "progress") {
            if (method !== "POST") {
              return errorResponse(
                405,
                "METHOD_NOT_ALLOWED",
                "POST is required for /v1/jobs/:id/progress",
                env,
                { Allow: "POST, OPTIONS" },
              );
            }
            const rawBody = await parseJsonBody(request);
            const progressReq = validateProgressRelayJobRequest(rawBody);
            const result = await updateRelayJobProgress(
              env.DB,
              jobId,
              progressReq,
              now,
            );
            return jsonResponse(result, 200, env);
          }

          if (action === "complete") {
            if (method !== "POST") {
              return errorResponse(
                405,
                "METHOD_NOT_ALLOWED",
                "POST is required for /v1/jobs/:id/complete",
                env,
                { Allow: "POST, OPTIONS" },
              );
            }
            const rawBody = await parseJsonBody(request);
            const completeReq = validateCompleteRelayJobRequest(rawBody);
            const result = await completeRelayJob(
              env.DB,
              jobId,
              completeReq,
              now,
            );
            return jsonResponse(result, 200, env);
          }

          if (action === "cancel") {
            if (method !== "POST") {
              return errorResponse(
                405,
                "METHOD_NOT_ALLOWED",
                "POST is required for /v1/jobs/:id/cancel",
                env,
                { Allow: "POST, OPTIONS" },
              );
            }
            const rawBody = await parseJsonBody(request);
            const cancelReq = validateCancelRelayJobRequest(rawBody);
            const result = await cancelRelayJob(env.DB, jobId, cancelReq, now);
            return jsonResponse(result, 200, env);
          }
        }
      }

      return errorResponse(404, "NOT_FOUND", `Route not found: ${pathname}`, env);
    } catch (err) {
      if (err instanceof HttpError) {
        return errorResponse(err.status, err.code, err.message, env);
      }
      console.error("Unhandled sync worker error:", err);
      return errorResponse(
        500,
        "INTERNAL_ERROR",
        "Internal sync server error",
        env,
      );
    }
  }

  return errorResponse(404, "NOT_FOUND", `Route not found: ${pathname}`, env);
}

const worker = {
  async fetch(request: Request, env: Env): Promise<Response> {
    return handleRequest(request, env);
  },
};

export default worker;
