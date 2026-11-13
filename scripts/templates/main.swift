import FabricAgentRole
import FabricAppRole

SuiteIsolation.refuseUnlessIsolated()
switch LaunchRole.select(CommandLine.arguments) {
case .agent: AgentRole.run()
case .app: AppRole.run()
}
