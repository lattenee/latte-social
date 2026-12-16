// Blocks postiz startup until its dependencies are really ready.
// Docker's restart policy starts every container at once on boot and ignores
// depends_on, and the backend gives up for good if Temporal is unreachable at
// boot (pm2 still shows it "online"). Mounted into the container and run before
// `pnpm run pm2`; exits 1 after TIMEOUT_MS so `restart: always` retries.
const net = require('net');
const { Connection } = require(
  require.resolve('@temporalio/client', { paths: ['/app', '/app/apps/backend'] })
);

const TIMEOUT_MS = 10 * 60 * 1000;
const RETRY_MS = 3000;
const temporalAddress = process.env.TEMPORAL_ADDRESS || 'temporal:7233';
const namespace = process.env.TEMPORAL_NAMESPACE || 'default';
const tcpDeps = [
  ['postiz-postgres', 5432],
  ['postiz-redis', 6379],
];

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const log = (msg) => console.log(`[wait-for-deps] ${msg}`);

const tcpReady = (host, port) =>
  new Promise((resolve) => {
    const socket = net.connect({ host, port, timeout: 3000 });
    const done = (ok) => {
      socket.destroy();
      resolve(ok);
    };
    socket.once('connect', () => done(true));
    socket.once('error', () => done(false));
    socket.once('timeout', () => done(false));
  });

const temporalReady = async () => {
  let connection;
  try {
    connection = await Connection.connect({
      address: temporalAddress,
      connectTimeout: 3000,
    });
    await connection.operatorService.listSearchAttributes({ namespace });
    return true;
  } catch {
    return false;
  } finally {
    await connection?.close().catch(() => {});
  }
};

const waitFor = async (name, check) => {
  while (!(await check())) {
    log(`${name} not ready, retrying`);
    await sleep(RETRY_MS);
  }
  log(`${name} ready`);
};

setTimeout(() => {
  log(`timed out after ${TIMEOUT_MS / 1000}s`);
  process.exit(1);
}, TIMEOUT_MS).unref();

Promise.all([
  ...tcpDeps.map(([host, port]) => waitFor(`${host}:${port}`, () => tcpReady(host, port))),
  waitFor(`temporal ${temporalAddress}`, temporalReady),
]).then(() => process.exit(0));
