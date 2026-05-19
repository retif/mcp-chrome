import { Server } from '@modelcontextprotocol/sdk/server/index.js';
import { setupTools } from './register-tools';

export let mcpServer: Server | null = null;

export const getMcpServer = () => {
  if (mcpServer) {
    return mcpServer;
  }
  mcpServer = new Server(
    {
      name: 'ChromeMcpServer',
      version: '1.0.0',
    },
    {
      capabilities: {
        tools: {},
      },
    },
  );

  setupTools(mcpServer);
  return mcpServer;
};

// Per-connection server. An MCP SDK `Server` binds to exactly ONE transport,
// so a shared singleton rejects a 2nd concurrent session with
// "Already connected to a transport", and an unclean disconnect leaves it
// wedged to a dead transport until process restart. Creating a fresh Server
// per transport (the official streamable-HTTP multi-session pattern) lets
// concurrent clients work and stops a dropped session blocking others.
export const createMcpServer = (): Server => {
  const server = new Server(
    {
      name: 'ChromeMcpServer',
      version: '1.0.0',
    },
    {
      capabilities: {
        tools: {},
      },
    },
  );
  setupTools(server);
  return server;
};
