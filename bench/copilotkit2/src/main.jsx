import { createRoot } from "react-dom/client";
import { CopilotKitProvider, CopilotChat } from "@copilotkit/react-core";
import "./app.css";
import { RenderUiTool } from "./RenderUiTool.jsx";

// CopilotKit 2.0: the provider talks to the runtime's REST routes (/api/copilotkit/info, /agent/bench/connect|run);
// its chat styles are injected by the provider (injectStyles, default true). The dev inspector is off: a production page.
function App() {
  return (
    <CopilotKitProvider runtimeUrl="/api/copilotkit" agentId="bench" enableInspector={false}>
      <RenderUiTool />
      <div className="full-chat">
        <CopilotChat agentId="bench" labels={{ chatInputPlaceholder: "Ask for a dashboard." }} />
      </div>
    </CopilotKitProvider>
  );
}

createRoot(document.getElementById("root")).render(<App />);
