import { defineRailway, project, service } from "railway/iac";

export default defineRailway(() => {
  const omxplorerWeb = service("omxplorer-web", {
    replicas: { "us-west2": 1 },
    healthcheck: "/health",
    healthcheckTimeout: 300,
    deploy: { restartPolicyType: "ALWAYS" },
  });

  return project("omxplorer", {
    variables: { managed: false },
    resources: [omxplorerWeb],
  });
});
