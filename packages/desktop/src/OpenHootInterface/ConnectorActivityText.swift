extension AppText {
    package static func connectorOutcome(_ state: String, running: Bool) -> AppText {
        switch state {
        case "done", "succeeded": AppText("已完成", "Completed")
        case "failed": AppText("失败", "Failed")
        case "started" where running: AppText("执行中", "Running")
        case "started", "unconfirmed": AppText("未收到结果", "Outcome unconfirmed")
        default: AppText(verbatim: state)
        }
    }
}
