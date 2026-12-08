import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { findCommand } from "./config";

// What `agy usage --json` prints, which Antigravity documents. The models in each group share a
// 5-hour and a weekly limit.
export interface GeminiBucket {
  window?: string;
  remaining_fraction?: number;
  // 1970-01-01T00:00:00Z while nothing has been used, as no reset is scheduled.
  reset_time?: string;
}

export interface GeminiGroup {
  name?: string;
  buckets?: GeminiBucket[];
}

export interface GeminiReport {
  status?: string;
  error?: unknown;
  command?: { data?: { groups?: GeminiGroup[] | null } | null } | null;
}

// Where the Antigravity CLI's installers put `agy`, for when it isn't on PATH.
const AGY_INSTALL_DIRS = [
  join(homedir(), ".local", "bin"),
  "/opt/homebrew/bin",
  "/usr/local/bin",
];

// agy would use these instead of the Google sign-in, which is the one with plan usage.
const API_KEY_VARIABLES = [
  "GEMINI_API_KEY",
  "GOOGLE_API_KEY",
  "GOOGLE_GENERATIVE_AI_API_KEY",
  "GOOGLE_APPLICATION_CREDENTIALS",
];

const MAX_OUTPUT = 1024 * 1024;

const SIGNED_OUT =
  /not (logged|signed) in|unauthenticated|authentication required|login required|please (log|sign) in/i;

// The report, or why there isn't one, from what agy printed and its exit code.
export function parseGeminiReport(
  stdout: string,
  stderr: string,
  code: number,
): GeminiReport {
  let report: GeminiReport | undefined;
  try {
    report = JSON.parse(stdout);
  } catch {}
  if (report?.status === "SUCCESS") return report;
  const error = typeof report?.error === "string" ? report.error.trim() : "";
  if (SIGNED_OUT.test(`${error}\n${stderr}`))
    throw new Error("agy is signed out (run: agy acp --login)");
  const detail =
    error ||
    stderr.trim().split("\n").at(-1)!.slice(0, 200) ||
    (report?.status ? `status ${report.status}` : "") ||
    (code ? `exit code ${code}` : "");
  throw new Error(
    detail ? `agy usage failed: ${detail}` : "unexpected agy usage output",
  );
}

// Runs `agy usage --json`, which reads the plan usage of the Google account agy is signed in to,
// without calling a model, and refreshes that sign-in itself. It runs in a private dir, with stdin
// closed and no controlling terminal, and without the API keys agy would use instead. Once the
// sign-in has ended agy would open a browser to sign in again, so `open`, `xdg-open` and
// $BROWSER there are scripts that fail. agy ignores SIGTERM, so past `timeout` it is killed with
// SIGKILL, along with anything it started that could hold its output open.
export async function fetchGeminiUsage(
  agy: string,
  { timeout = 60_000, env = process.env } = {},
): Promise<GeminiReport> {
  const path = findCommand(agy, AGY_INSTALL_DIRS);
  if (!path)
    throw new Error(
      `agy not found: ${agy} (install the Antigravity CLI, or set agy to its path)`,
    );
  const dir = await mkdtemp(join(tmpdir(), "subsmash-agy-"));
  try {
    for (const command of ["open", "xdg-open"])
      await writeFile(join(dir, command), "#!/bin/sh\nexit 1\n", {
        mode: 0o700,
      });
    const childEnv: Record<string, string | undefined> = {
      ...env,
      AGY_CLI_DISABLE_AUTO_UPDATE: "true",
      BROWSER: join(dir, "open"),
      PATH: [dir, env.PATH].filter(Boolean).join(":"),
    };
    for (const key of API_KEY_VARIABLES) delete childEnv[key];
    const proc = Bun.spawn([path, "usage", "--json"], {
      cwd: dir,
      env: childEnv,
      stdin: "ignore",
      stdout: "pipe",
      stderr: "pipe",
      detached: true,
      maxBuffer: MAX_OUTPUT,
      killSignal: "SIGKILL",
    });
    let timedOut = false;
    const timer = setTimeout(() => {
      timedOut = true;
      try {
        process.kill(-proc.pid, "SIGKILL");
      } catch {}
    }, timeout);
    const [stdout, stderr, code] = await Promise.all([
      new Response(proc.stdout).text(),
      new Response(proc.stderr).text(),
      proc.exited,
    ]).finally(() => clearTimeout(timer));
    if (timedOut)
      throw new Error(`agy usage timed out after ${timeout / 1000}s`);
    if (Buffer.byteLength(stdout) + Buffer.byteLength(stderr) > MAX_OUTPUT)
      throw new Error("agy usage printed too much output");
    return parseGeminiReport(stdout, stderr, code);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}
