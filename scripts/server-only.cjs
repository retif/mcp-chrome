#!/usr/bin/env node
"use strict";

// Server-only mode - runs HTTP/SSE server without native messaging host
// Useful for systemd services or standalone server deployment

const path = require('path');
const Server = require(path.join(__dirname, '../app/native-server/dist/server')).Server;

const server = new Server();

async function main() {
    try {
        const port = parseInt(process.env.CHROME_MCP_PORT || '12306', 10);

        console.log(`Starting Chrome MCP Server (server-only mode)...`);
        await server.start(port);
        console.log(`Chrome MCP Server listening on http://127.0.0.1:${port}`);
        console.log(`  - Ping: http://127.0.0.1:${port}/ping`);
        console.log(`  - SSE:  http://127.0.0.1:${port}/sse`);
        console.log(`  - MCP:  http://127.0.0.1:${port}/mcp`);
    } catch (error) {
        console.error(`Failed to start server: ${error.message}`);
        process.exit(1);
    }
}

// Handle signals
process.on('SIGINT', async () => {
    console.log('\nReceived SIGINT, shutting down...');
    await server.stop();
    process.exit(0);
});

process.on('SIGTERM', async () => {
    console.log('\nReceived SIGTERM, shutting down...');
    await server.stop();
    process.exit(0);
});

main();
