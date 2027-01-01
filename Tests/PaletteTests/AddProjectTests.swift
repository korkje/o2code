import T3Kit
import Testing
@testable import Palette

@Suite struct PathTests {
  @Test func startsWhereTheSettingSays() {
    #expect(Paths.initial(nil) == "~/")
    #expect(Paths.initial("  ") == "~/")
    #expect(Paths.initial("code") == "~/code/")
    #expect(Paths.initial("/srv/repos") == "/srv/repos/")
    #expect(Paths.initial("~/dev/") == "~/dev/")
  }

  @Test func splitsWhatIsTyped() {
    #expect(Paths.directory("~/dev/har") == "~/dev/")
    #expect(Paths.leaf("~/dev/har") == "har")
    #expect(Paths.leaf("~/dev/") == "")
    #expect(Paths.append("~/dev/har", "harbor") == "~/dev/harbor/")
    #expect(Paths.parent("~/dev/") == "~/")
    #expect(Paths.parent("~/") == nil)
    #expect(Paths.parent("/") == nil)
  }

  @Test func worksOutDots() {
    #expect(Paths.resolved("~/a/../b/") == "~/b")
    #expect(Paths.resolved("/a/./b") == "/a/b")
    #expect(Paths.resolved("~/..") == "~/..")
    #expect(Paths.resolved("C:\\a\\..\\b") == "C:\\b")
    #expect(Paths.title("~/dev/harbor/") == "harbor")
  }

  // T3's case from projectPaths.test.ts.
  @Test func findsAProjectHoweverThePathIsWritten() {
    #expect(Paths.same("C:\\Work\\Repo", "C:/Work/Repo/"))
    #expect(Paths.same("/repo/app/", "/repo/app"))
    #expect(!Paths.same("/repo/app", "/repo/App"))
    #expect(!Paths.same("", ""))
  }

  @Test func hidesDotFoldersUntilADot() {
    #expect(Paths.visible([".git", "src"], leaf: "") == ["src"])
    #expect(Paths.visible([".git", "src"], leaf: ".g") == [".git"])
  }
}

@Suite struct CloneTests {
  @Test func readsWhatIsPasted() {
    #expect(Clone.url("acme/repo") == "https://github.com/acme/repo.git")
    #expect(Clone.url("https://github.com/acme/repo/tree/main") == "https://github.com/acme/repo")
    #expect(Clone.url("https://gitlab.com/group/sub/repo/-/merge_requests/1") == "https://gitlab.com/group/sub/repo")
    #expect(Clone.url("git@github.com:acme/repo.git") == "git@github.com:acme/repo.git")
  }

  // From T3's cloneUrl.test.ts.
  @Test func namesTheFolder() {
    #expect(Clone.folder("https://github.com/acme/repo.git", ghq: false) == "repo")
    #expect(Clone.folder("https://github.com/acme/repo.git", ghq: true) == "github.com/acme/repo")
    #expect(Clone.folder("ssh://git@gitlab.com:2222/group/sub/repo.git", ghq: true) == "gitlab.com/group/sub/repo")
    #expect(Clone.folder("git@forge.example:team#1/spec#2026.git", ghq: true) == "forge.example/team#1/spec#2026")
    #expect(Clone.folder("https://forge.example/team/spec.git#readme", ghq: true) == "forge.example/team/spec")
    #expect(Clone.folder("C:/repos/project.git", ghq: true) == "project")
  }

  @Test func keepsTheFolderAtTheEndWhileWalking() {
    #expect(Clone.entering("code", from: "~/repo", leaf: "repo") == "~/code/repo")
    #expect(Clone.entering("Repo", from: "~/repo", leaf: "repo") == "~/Repo/")
  }

  @Test func offersReadyHostsFirstAndOnlyGitHubUnasked() {
    let discovery: JSON = ["sourceControlProviders": [
      ["kind": "gitlab", "status": "available", "auth": ["status": "authenticated"]],
      ["kind": "github", "status": "available", "auth": ["status": "unauthenticated"]],
    ]]
    #expect(CloneSource.list(discovery: discovery, offered: nil).map(\.kind) == ["url", "github"])
    let both = CloneSource.list(discovery: discovery, offered: ["gitlab": true])
    #expect(both.map(\.kind) == ["url", "gitlab", "github"])
    #expect(both.map(\.isReady) == [true, true, false])
  }
}
