import { z } from "zod";
import { useFrontendTool } from "@copilotkit/react-core";
import { Node } from "./components.jsx";

// The agent calls render_ui({ui: node}); CopilotKit 2.0 hands render() the partial args while they stream
// (status "inProgress"), then the whole args ("executing", "complete").
export function RenderUiTool() {
  useFrontendTool({
    name: "render_ui",
    description: "Draw a UI tree in the chat.",
    parameters: z.object({ ui: z.record(z.string(), z.any()).describe("The root node: {component, ...props, children}") }),
    handler: async () => ({ shown: true }),
    render: ({ args, status }) => (
      <div className="genui" data-status={status}>
        <Node node={args?.ui} />
      </div>
    ),
  });
  return null;
}
