import { describe, expect, test } from "bun:test";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fetchGeminiUsage, parseGeminiReport } from "./gemini";

// An agy that runs `script` with sh.
async function withAgy(script: string, fn: (agy: string) => Promise<void>) {
  const dir = await mkdtemp(join(tmpdir(), "subsmash-test-"));
  try {
    const agy = join(dir, "agy");
    await writeFile(agy, `#!/bin/sh\n${script}\n`, { mode: 0o755 });
    await fn(agy);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

const report = {
  status: "SUCCESS",
  command: {
    name: "usage",
    data: {
      groups: [
        {
          name: "Gemini Models",
          buckets: [
            {
              window: "5h",
              remaining_fraction: 0.5,
              reset_time: "2026-12-08T13:20:16Z",
            },
          ],
        },
      ],
    },
  },
};

describe("fetchGeminiUsage", () => {
  test("returns the report agy prints", async () => {
    await withAgy(
      `[ "$*" = "usage --json" ] && echo '${JSON.stringify(report)}'`,
      async (agy) => {
        expect(await fetchGeminiUsage(agy)).toEqual(report);
      },
    );
  });

  test("runs agy without API keys, and unable to open a browser", async () => {
    const env = {
      ...process.env,
      GEMINI_API_KEY: "key",
      GOOGLE_API_KEY: "key",
      GOOGLE_GENERATIVE_AI_API_KEY: "key",
      GOOGLE_APPLICATION_CREDENTIALS: "/key.json",
      AGY_CLI_DISABLE_AUTO_UPDATE: "false",
    };
    // Each launcher is only run if it's in the private dir agy runs in.
    const script = `
for name in GEMINI_API_KEY GOOGLE_API_KEY GOOGLE_GENERATIVE_AI_API_KEY GOOGLE_APPLICATION_CREDENTIALS AGY_CLI_DISABLE_AUTO_UPDATE; do
  result="$result $(printenv "$name" || echo unset)"
done
for launcher in open xdg-open "$BROWSER"; do
  path=$(command -v "$launcher")
  if [ -n "$path" ] && [ "$(dirname "$path")" -ef . ] && ! "$path" https://example.com; then
    result="$result blocked"
  else
    result="$result open"
  fi
done
printf '{"status": "ERROR", "error": "%s"}' "$result"`;
    await withAgy(script, async (agy) => {
      await expect(fetchGeminiUsage(agy, { env })).rejects.toThrow(
        "agy usage failed: unset unset unset unset true blocked blocked blocked",
      );
    });
  });

  test("reports a signed-out agy", async () => {
    await withAgy(
      "echo 'not signed in; run `agy` to sign in first' >&2; exit 1",
      async (agy) => {
        await expect(fetchGeminiUsage(agy)).rejects.toThrow(
          "agy is signed out (run: agy acp --login)",
        );
      },
    );
  });

  test("reports a report that isn't a success", async () => {
    await withAgy(
      `echo '{"status": "ERROR", "error": "quota service unavailable"}'; exit 1`,
      async (agy) => {
        await expect(fetchGeminiUsage(agy)).rejects.toThrow(
          "agy usage failed: quota service unavailable",
        );
      },
    );
  });

  test("reports agy failing without a report", async () => {
    await withAgy("echo 'starting'; echo 'boom' >&2; exit 2", async (agy) => {
      await expect(fetchGeminiUsage(agy)).rejects.toThrow(
        "agy usage failed: boom",
      );
    });
  });

  test("kills agy and what it started when it takes too long", async () => {
    await withAgy(
      `[ "$1" = usage ] || exit 0; trap '' TERM; sleep 10 & echo $! > "$0.child"; wait`,
      async (agy) => {
        Bun.spawnSync([agy]);
        await expect(fetchGeminiUsage(agy, { timeout: 500 })).rejects.toThrow(
          "agy usage timed out after 0.5s",
        );
        const child = Number(await Bun.file(`${agy}.child`).text());
        const alive = () => {
          try {
            return process.kill(child, 0);
          } catch {
            return false;
          }
        };
        const deadline = Date.now() + 2000;
        while (alive() && Date.now() < deadline) await Bun.sleep(10);
        expect(alive()).toBe(false);
      },
    );
  });

  test("reports agy missing", async () => {
    await expect(fetchGeminiUsage("/nonexistent/agy")).rejects.toThrow(
      "agy not found: /nonexistent/agy",
    );
  });
});

describe("parseGeminiReport", () => {
  test("reports output that isn't a report", () => {
    expect(() => parseGeminiReport("", "", 0)).toThrow(
      "unexpected agy usage output",
    );
    expect(() => parseGeminiReport('{"status": "ERROR"}', "", 1)).toThrow(
      "agy usage failed: status ERROR",
    );
  });
});
