import FabricAgentRole
import FabricAppRole
import FabricCore

SuiteIsolation.refuseUnlessIsolated()
switch LaunchRole.select(CommandLine.arguments) {
case .agent: AgentRole.run()
case .app: AppRole.run()
}
