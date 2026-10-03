import FabricAgentRole
import FabricAppRole

switch LaunchRole.select(CommandLine.arguments) {
case .agent: AgentRole.run()
case .app: AppRole.run()
}
AppRole.run()
