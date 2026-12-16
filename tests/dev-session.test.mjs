import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { createConnection } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { test } from "node:test";

for (const signal of ["SIGHUP", "SIGKILL"]) {
  test(
    `${signal} during compilation stops the private build group`,
    { timeout: 5000 },
    async (t) => {
      const cwd = mkdtempSync(join(tmpdir(), "openhoot-build-"));
      t.after(() => rmSync(cwd, { recursive: true, force: true }));
      mkdirSync(join(cwd, "scripts/lib"), { recursive: true });
      copyFileSync("scripts/lib/dev-build.sh", join(cwd, "scripts/lib/dev-build.sh"));
      writeFileSync(
        join(cwd, "scripts/build.sh"),
        `trap 'echo stopped; exit 1' TERM
sleep 10 &
echo compiling
wait
`,
      );
      const runner = spawn(process.execPath, [resolve("scripts/lib/dev-session.mjs"), "--build"], {
        cwd,
      });
      t.after(() => runner.kill("SIGKILL"));
      const closed = once(runner, "close");
      const lines = createInterface({ input: runner.stdout })[Symbol.asyncIterator]();
      assert.equal((await lines.next()).value, "compiling");
      runner.kill(signal);
      assert.equal((await lines.next()).value, "stopped");
      // The sleep child inherits stdout, so close also waits for that descendant.
      assert.deepEqual(await closed, signal === "SIGKILL" ? [null, signal] : [0, null]);
    },
  );
}

// Fake open -W reports each new socket and waits for the test to supply its exit code.
function launch(t) {
  const bin = mkdtempSync(join(tmpdir(), "openhoot-test-"));
  writeFileSync(
    join(bin, "open"),
    `#!/bin/sh
for arg do
  case "$arg" in OPENHOOT_DEV_CONSOLE=*) echo "$arg";; esac
done
read -r code || exit 1
exit "$code"
`,
    { mode: 0o700 },
  );
  const runner = spawn(process.execPath, ["scripts/lib/dev-session.mjs", "Dummy.app"], {
    env: { PATH: bin },
  });
  const closed = once(runner, "close");
  const lines = createInterface({ input: runner.stdout })[Symbol.asyncIterator]();
  let errors = "";
  runner.stderr.on("data", (chunk) => (errors += chunk));
  t.after(() => {
    runner.stdin.end();
    if (runner.exitCode === null && runner.signalCode === null) runner.kill("SIGKILL");
    rmSync(bin, { recursive: true, force: true });
  });

  async function read(pattern) {
    while (true) {
      const { done, value } = await lines.next();
      assert.ok(!done, `Missing ${pattern}. ${errors}`);
      if (pattern.test(value)) return value;
    }
  }

  async function session() {
    const path = (await read(/^OPENHOOT_DEV_CONSOLE=/)).split("=")[1];
    assert.match(path, /^\/tmp\/openhoot-dev-\w{6}\/console$/);
    // SIGKILL bypasses the runner's finally block.
    t.after(() => rmSync(dirname(path), { recursive: true, force: true }));
    async function connect(name) {
      const socket = createConnection({ path, allowHalfOpen: true });
      t.after(() => socket.destroy());
      socket.write(`${name} started\n`);
      assert.equal(await read(/ started$/), `${name} started`);
      return socket;
    }
    function reportExit(outcome) {
      writeFileSync(path + ".exit", outcome, { flag: "wx" });
    }
    return { path, connect, reportExit };
  }
  return { runner, closed, read, session, errors: () => errors };
}

for (const signal of ["SIGINT", "SIGHUP", "SIGTERM"]) {
  test(
    `${signal} stops both live streams and drains their final lines`,
    { timeout: 5000 },
    async (t) => {
      const { runner, closed, read, session } = launch(t);
      const { path, connect } = await session();
      const app = await connect("app");
      const core = await connect("core");
      const disconnected = Promise.all([once(app, "end"), once(core, "end")]);
      runner.kill(signal);
      await disconnected;
      app.end("app stopped\n");
      runner.stdin.end("0\n");
      assert.equal(await read(/ stopped$/), "app stopped");
      core.end("core stopped\n");
      assert.equal(await read(/ stopped$/), "core stopped");
      assert.deepEqual(await closed, [0, null]);
      assert.ok(!existsSync(dirname(path)));
    },
  );
}

test("relaunch replaces the socket and keeps streaming", { timeout: 5000 }, async (t) => {
  const { runner, closed, session } = launch(t);
  const first = await session();
  const app = await first.connect("app");
  app.end("relaunch\n");
  first.reportExit("stopped");
  runner.stdin.write("0\n");
  const next = await session();
  assert.notEqual(first.path, next.path);
  assert.ok(!existsSync(dirname(first.path)));
  (await next.connect("replacement")).end();
  next.reportExit("stopped");
  runner.stdin.end("0\n");
  assert.deepEqual(await closed, [0, null]);
});

test("a clean quit succeeds even if the final log is dropped", { timeout: 5000 }, async (t) => {
  const { runner, closed, session } = launch(t);
  const { connect, reportExit } = await session();
  (await connect("app")).end("12:00:00.000Z [app] INFO app.launched\n");
  reportExit("stopped");
  runner.stdin.end("0\n");
  assert.deepEqual(await closed, [0, null]);
});

test("a duplicate instance exits successfully without logs", { timeout: 5000 }, async (t) => {
  const { runner, closed, session } = launch(t);
  (await session()).reportExit("duplicate");
  runner.stdin.end("0\n");
  assert.deepEqual(await closed, [0, null]);
});

test("startup failure before logging overrides open -W success", { timeout: 5000 }, async (t) => {
  const { runner, closed, session, errors } = launch(t);
  (await session()).reportExit("startup-failed");
  runner.stdin.end("0\n");
  assert.deepEqual(await closed, [1, null]);
  assert.match(errors(), /could not start/);
});

test("a crash before connecting fails even without logs", { timeout: 5000 }, async (t) => {
  const { runner, closed, session } = launch(t);
  await session();
  runner.stdin.end("0\n");
  assert.deepEqual(await closed, [1, null]);
});

test("a crash after requesting a reopen does not relaunch", { timeout: 5000 }, async (t) => {
  const { runner, closed, session, errors } = launch(t);
  const { connect } = await session();
  (await connect("app")).end("relaunch\n12:00:00.000Z [app] INFO app.stopped\n");
  runner.stdin.end("0\n");
  assert.deepEqual(await closed, [1, null]);
  assert.match(errors(), /without confirming a clean shutdown/);
});

test(
  "an app crash waits for helper shutdown and fails the session",
  { timeout: 5000 },
  async (t) => {
    const { runner, closed, read, session } = launch(t);
    const { connect } = await session();
    const app = await connect("app");
    const core = await connect("core");
    app.end("12:00:00.000Z [app] INFO app.launched\n");
    runner.stdin.end("0\n");
    core.end("12:00:01.000Z [core] INFO core.stopped\n");
    await read(/core\.stopped$/);
    assert.deepEqual(await closed, [1, null]);
  },
);

test(
  "launch failure preserves the exit code and removes the socket",
  { timeout: 5000 },
  async (t) => {
    const { runner, closed, session } = launch(t);
    const { path } = await session();
    runner.stdin.end("17\n");
    assert.deepEqual(await closed, [17, null]);
    assert.ok(!existsSync(dirname(path)));
  },
);

test(
  "a killed launcher disconnects the app without a signal handler",
  { timeout: 5000 },
  async (t) => {
    const { runner, closed, session } = launch(t);
    const app = await (await session()).connect("app");
    const disconnected = once(app, "end");
    runner.kill("SIGKILL");
    await disconnected;
    runner.stdin.end("0\n");
    assert.deepEqual(await closed, [null, "SIGKILL"]);
  },
);
