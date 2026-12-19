// Guard: MCP server requires Node.js >= 20
const major = parseInt(process.versions.node.split('.')[0], 10);
if (major < 20) {
  process.stderr.write(
    `Claude Octopus MCP server requires Node.js >= 20 (found ${process.versions.node}). ` +
    'Upgrade Node.js or the MCP server will not start.\n'
  );
  process.exit(1);
}
