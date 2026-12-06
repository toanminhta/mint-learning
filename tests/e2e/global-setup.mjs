import { mintTestServer } from './server.mjs';

export default async function globalSetup() {
  const server = mintTestServer();
  const port = Number(process.env.MINT_TEST_PORT ?? '4173');
  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(port, '127.0.0.1', resolve);
  });
  return () => new Promise((resolve, reject) => {
    server.close((error) => error ? reject(error) : resolve());
    server.closeAllConnections();
  });
}
