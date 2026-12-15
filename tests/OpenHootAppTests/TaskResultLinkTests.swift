import Foundation
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import Testing

@MainActor
struct TaskResultLinkTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func markdownLink(_ target: String) throws -> URL {
        let text = try AttributedString(
            markdown: "[本地 issue 草稿](\(target))",
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        return try #require(text.runs.compactMap(\.link).first)
    }

    private func task(detail: String? = nil) -> TaskSnapshot {
        TaskSnapshot(
            id: "fixture", seq: 1, origin: .user, kind: .code, title: "Task", dispatchText: "Task",
            status: .done, progress: nil, summary: nil, detail: detail, startedAt: 1, finishedAt: 2)
    }

    @Test func relativeMarkdownLinksUseTheTaskFolderAndDecodeOnlyOnce() throws {
        let base = URL(fileURLWithPath: "/tmp/task results", isDirectory: true)
        for (target, filename) in [
            ("issue-draft.md", "issue-draft.md"),
            ("./notes/../issue-draft.md#L12", "issue-draft.md"),
            ("%E4%B8%AD%E6%96%87%20%E8%8D%89%E7%A8%BF.md", "中文 草稿.md"),
            ("draft%2520literal%25.md", "draft%20literal%.md"),
            ("draft%23one%3F.md", "draft#one?.md"),
        ] {
            let destination = try TaskResultLink.destination(
                for: markdownLink(target), relativeTo: base)
            #expect(destination == .local(base.appendingPathComponent(filename)))
        }
    }

    @Test func absoluteAndFileURLsDoNotRequireATaskFolder() throws {
        let file = URL(fileURLWithPath: "/tmp/中文 草稿.md")
        for link in [
            try markdownLink(file.path(percentEncoded: true)),
            try markdownLink(file.absoluteString),
        ] {
            #expect(try TaskResultLink.destination(for: link, relativeTo: nil) == .local(file))
        }
        let localhost = try markdownLink("file://localhost/tmp/draft.md")
        #expect(
            try TaskResultLink.destination(for: localhost, relativeTo: nil)
                == .local(URL(fileURLWithPath: "/tmp/draft.md")))
    }

    @Test func webAndMailLinksKeepSystemHandling() throws {
        for target in [
            "https://example.com/result?q=one#two", "http://example.com", "mailto:test@example.com",
        ] {
            #expect(
                try TaskResultLink.destination(for: markdownLink(target), relativeTo: nil)
                    == .system)
        }
    }

    @Test func unresolvedPathsNeverFallBackToTheProcessWorkingDirectory() throws {
        #expect(throws: TaskResultLink.Failure.missingTaskFolder) {
            try TaskResultLink.destination(for: markdownLink("issue-draft.md"), relativeTo: nil)
        }
        for target in [
            "file://other-host/tmp/draft.md", "file:relative.md", "?query#section",
            "/tmp/bad%00name",
        ] {
            #expect(throws: TaskResultLink.Failure.invalidPath) {
                try TaskResultLink.destination(for: #require(URL(string: target)), relativeTo: nil)
            }
        }
    }

    @Test func fragmentOnlyLinksDoNotRequireAFileOrTaskFolder() throws {
        for target in ["#section", "#%E4%B8%AD%E6%96%87", "#"] {
            #expect(
                try TaskResultLink.destination(for: markdownLink(target), relativeTo: nil)
                    == .fragment)
        }
    }

    @Test func localFilesOpenInTheirDefaultAppAndDirectoriesAreRevealed() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("中文 草稿.md")
        try Data("draft".utf8).write(to: file)
        var opened: [URL] = []
        var revealed: [URL] = []
        for url in [file, base] {
            try await TaskResultLink.openLocal(
                url, openFile: { opened.append($0) }, revealDirectory: { revealed.append($0) })
        }
        #expect(opened == [file])
        #expect(revealed == [base])
    }

    @Test func missingFilesNeverReachTheSystemOpener() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("missing.md")
        var opened = false
        var revealed = false
        await #expect(throws: TaskResultLink.Failure.notFound(file.path)) {
            try await TaskResultLink.openLocal(
                file, openFile: { _ in opened = true }, revealDirectory: { _ in revealed = true })
        }
        #expect(!opened && !revealed)
    }

    @Test func launchServicesFailureBecomesAnAppMessage() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("draft.md")
        try Data().write(to: file)
        await #expect(throws: TaskResultLink.Failure.cannotOpen(file.path)) {
            try await TaskResultLink.openLocal(
                file, openFile: { _ in throw NSError(domain: NSOSStatusErrorDomain, code: -50) },
                revealDirectory: { _ in Issue.record("A regular file must not use Finder reveal") })
        }
        let error = AppText(error: TaskResultLink.Failure.notFound(file.path))
        #expect(error.text(in: .chinese).contains("文件不存在"))
        #expect(error.text(in: .english).contains("File not found"))
    }

    @Test func taskFolderUsesTheParentOfAResultFile() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let work = home.appendingPathComponent("tasks/fixture/work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let result = work.appendingPathComponent("result.md")
        try Data().write(to: result)
        let folder = try #require(
            TaskFolder.url(for: task(detail: "Result: `\(result.path)`"), home: home))
        #expect(folder == work)
        #expect(
            try TaskResultLink.destination(for: markdownLink("issue-draft.md"), relativeTo: folder)
                == .local(work.appendingPathComponent("issue-draft.md")))
    }

    @Test func taskFolderFallsBackToExistingRepoOrWorkDirectories() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(TaskFolder.url(for: task(), home: home) == nil)
        let work = home.appendingPathComponent("tasks/fixture/work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        #expect(TaskFolder.url(for: task(), home: home) == work)
        let repo = home.appendingPathComponent("tasks/fixture/repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        #expect(TaskFolder.url(for: task(), home: home) == repo)
    }

    @Test func relativeLinksKeepTheExecutionBaseAfterMentioningANestedFile() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let work = home.appendingPathComponent("tasks/fixture/work", isDirectory: true)
        let out = work.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let report = out.appendingPathComponent("report.md")
        let draft = out.appendingPathComponent("issue-draft.md")
        try Data().write(to: report)
        try Data().write(to: draft)
        let result = task(detail: "Report: `\(report.path)`\n[draft](out/issue-draft.md)")

        #expect(TaskFolder.url(for: result, home: home) == out)
        let base = try #require(TaskFolder.workingDirectory(for: result, home: home))
        #expect(base == work)
        #expect(
            try TaskResultLink.destination(
                for: markdownLink("out/issue-draft.md"), relativeTo: base)
                == .local(draft))
    }

    @Test func executionBaseDoesNotFallBackToOtherMentionedDirectories() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let otherWork = home.appendingPathComponent("tasks/other/work", isDirectory: true)
        let repo = home.appendingPathComponent("tasks/fixture/repo", isDirectory: true)
        try FileManager.default.createDirectory(at: otherWork, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let result = task(detail: "Related task: `\(otherWork.path)`")
        #expect(TaskFolder.url(for: result, home: home) == otherWork)
        #expect(TaskFolder.workingDirectory(for: result, home: home) == nil)
        #expect(throws: TaskResultLink.Failure.missingTaskFolder) {
            try TaskResultLink.destination(
                for: markdownLink("draft.md"),
                relativeTo: TaskFolder.workingDirectory(for: result, home: home))
        }

        let work = home.appendingPathComponent("tasks/fixture/work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        #expect(TaskFolder.workingDirectory(for: result, home: home) == work)
        #expect(TaskFolder.workingDirectory(for: task(), home: home) == work)
    }
}
