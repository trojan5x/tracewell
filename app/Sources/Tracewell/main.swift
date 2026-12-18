import Foundation

// `Tracewell mcp` runs the MCP server for AI agents (stdin/stdout, no window).
// Anything else opens the app.
if CommandLine.arguments.dropFirst().first == "mcp" {
    MCPBridge.run()
} else {
    TracewellApp.main()
}
