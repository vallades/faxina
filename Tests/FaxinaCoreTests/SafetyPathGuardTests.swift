import Foundation
import Testing

@testable import FaxinaCore

private enum Verdict: Equatable {
    case allowed, notFound, outside, protected, link, otherVolume
}

private func verdict(_ guardian: PathGuard, _ url: URL) -> Verdict {
    do {
        try guardian.check(url)
        return .allowed
    } catch GuardError.notFound {
        return .notFound
    } catch GuardError.outsideAllowedRoots {
        return .outside
    } catch GuardError.protectedPath {
        return .protected
    } catch GuardError.symbolicLink {
        return .link
    } catch GuardError.otherVolume {
        return .otherVolume
    } catch {
        Issue.record("unexpected error: \(error)")
        return .notFound
    }
}

private func resolved(_ url: URL) throws -> URL {
    let pointer = try #require(realpath(url.path, nil))
    defer { free(pointer) }
    return URL(fileURLWithPath: String(cString: pointer))
}

/// `root/app/node_modules/pkg` plus a `PathGuard` for `root`.
private struct Layout {
    let sandbox: SafetySandbox
    let root: URL
    let modules: URL

    init() throws {
        sandbox = try SafetySandbox()
        root = try sandbox.directory("root")
        try sandbox.file("root/app/node_modules/pkg/index.js")
        modules = sandbox.path("root/app/node_modules")
    }

    func guardian(protecting protected: [URL] = [], roots: [URL]? = nil) -> PathGuard {
        PathGuard(allowedRoots: roots ?? [root], protectedPaths: protected)
    }
}

@Suite struct PathGuardRootTests {
    @Test func acceptsFolderBelowRoot() throws {
        let layout = try Layout()
        #expect(verdict(layout.guardian(), layout.modules) == .allowed)
        #expect(verdict(layout.guardian(), layout.sandbox.path("root/app")) == .allowed)
        #expect(verdict(layout.guardian(), layout.sandbox.path("root/./app//node_modules/")) == .allowed)
    }

    @Test func toleratesLinksAboveTheRoot() throws {
        let layout = try Layout()
        // A link of our own above the root, as `/var` is above the temporary folder.
        let above = try layout.sandbox.link("above", to: layout.sandbox.url)
        let linkedRoot = above.appendingPathComponent("root")
        let linkedModules = linkedRoot.appendingPathComponent("app/node_modules")
        let physicalRoot = try resolved(layout.root)
        let physicalModules = try resolved(layout.modules)
        #expect(physicalRoot.path != linkedRoot.path)
        #expect(verdict(layout.guardian(roots: [linkedRoot]), physicalModules) == .allowed)
        #expect(verdict(layout.guardian(roots: [physicalRoot]), linkedModules) == .allowed)
    }

    @Test func everyHopOfAProtectedLinkChainCounts() throws {
        let layout = try Layout()
        let outside = try layout.sandbox.directory("outside")
        let hop = try layout.sandbox.link("root/app/node_modules/hop", to: outside)
        let keep = try layout.sandbox.link("keep", to: hop)
        #expect(verdict(layout.guardian(protecting: [keep]), layout.modules) == .protected)
    }

    @Test func toleratesRootConfiguredAsLink() throws {
        let layout = try Layout()
        let alias = try layout.sandbox.link("alias", to: layout.root)
        let guardian = layout.guardian(roots: [alias])
        #expect(verdict(guardian, alias.appendingPathComponent("app/node_modules")) == .allowed)
        #expect(verdict(guardian, layout.modules) == .allowed)
        #expect(verdict(guardian, layout.root) == .outside)
        #expect(verdict(guardian, alias) != .allowed)
    }

    @Test func rejectsMissingPath() throws {
        let layout = try Layout()
        #expect(verdict(layout.guardian(), layout.sandbox.path("root/nope")) == .notFound)
        #expect(verdict(layout.guardian(), layout.sandbox.path("root/app/node_modules/pkg/index.js/x")) == .notFound)
    }

    @Test func rejectsRootItselfAndAnythingAbove() throws {
        let layout = try Layout()
        #expect(verdict(layout.guardian(), layout.root) == .outside)
        #expect(verdict(layout.guardian(), layout.sandbox.path("root/")) == .outside)
        #expect(verdict(layout.guardian(), layout.sandbox.url) == .outside)
        #expect(verdict(layout.guardian(), URL(fileURLWithPath: "/")) == .outside)
        if FileManager.default.fileExists(atPath: layout.sandbox.path("ROOT").path) {
            #expect(verdict(layout.guardian(), layout.sandbox.path("ROOT")) == .outside)
        }
    }

    @Test func rejectsNestedRootAndFolderHoldingOne() throws {
        let layout = try Layout()
        let nested = layout.sandbox.path("root/app/node_modules/pkg")
        let guardian = layout.guardian(roots: [layout.root, nested])
        #expect(verdict(guardian, nested) == .outside)
        #expect(verdict(guardian, layout.modules) == .outside)
    }

    @Test func comparesComponentsNotPrefixes() throws {
        let layout = try Layout()
        try layout.sandbox.directory("root-other/node_modules")
        #expect(verdict(layout.guardian(), layout.sandbox.path("root-other/node_modules")) == .outside)
        #expect(verdict(layout.guardian(), layout.sandbox.path("root-other")) == .outside)
    }

    @Test func rejectsDotDot() throws {
        let layout = try Layout()
        try layout.sandbox.directory("elsewhere")
        #expect(verdict(layout.guardian(), layout.sandbox.path("root/../elsewhere")) == .outside)
        #expect(verdict(layout.guardian(), layout.sandbox.path("root/app/../app/node_modules")) == .outside)
        #expect(verdict(layout.guardian(), layout.modules.appendingPathComponent("..")) == .outside)
    }

    @Test func rejectsEverythingWithoutUsableRoots() throws {
        let layout = try Layout()
        #expect(verdict(layout.guardian(roots: []), layout.modules) == .outside)
        #expect(verdict(layout.guardian(roots: [layout.sandbox.path("gone")]), layout.modules) == .outside)
    }

    @Test func rejectsUnusableURLs() throws {
        let layout = try Layout()
        let web = try #require(URL(string: "https://example.com" + layout.modules.path))
        #expect(verdict(layout.guardian(), web) == .outside)
        let nul = try #require(URL(string: layout.modules.absoluteString + "%00x"))
        #expect(verdict(layout.guardian(), nul) == .outside)
    }

    @Test func rejectsLinkTarget() throws {
        let layout = try Layout()
        try layout.sandbox.directory("outside")
        let out = try layout.sandbox.link("root/out", to: layout.sandbox.path("outside"))
        let inside = try layout.sandbox.link("root/inside", to: layout.modules)
        let dangling = try layout.sandbox.link("root/dangling", to: layout.sandbox.path("gone"))
        #expect(verdict(layout.guardian(), out) == .link)
        #expect(verdict(layout.guardian(), inside) == .link)
        #expect(verdict(layout.guardian(), dangling) == .link)
        #expect(verdict(layout.guardian(), URL(fileURLWithPath: out.path + "/", isDirectory: true)) == .link)
    }

    @Test func rejectsLinkBetweenRootAndTarget() throws {
        let layout = try Layout()
        try layout.sandbox.directory("outside/node_modules")
        try layout.sandbox.link("root/out", to: layout.sandbox.path("outside"))
        try layout.sandbox.link("root/shortcut", to: layout.sandbox.path("root/app"))
        try layout.sandbox.link("root/loop", to: layout.root)
        for path in ["root/out/node_modules", "root/shortcut/node_modules", "root/loop/app/node_modules"] {
            #expect(verdict(layout.guardian(), layout.sandbox.path(path)) == .link, "\(path)")
        }
    }

    @Test func rejectsOutsideLinkIntoSubfolder() throws {
        let layout = try Layout()
        let alias = try layout.sandbox.link("alias", to: layout.sandbox.path("root/app"))
        #expect(verdict(layout.guardian(), alias.appendingPathComponent("node_modules")) == .outside)
    }

    @Test func rejectsOtherVolume() {
        // devfs is always mounted at /dev, so no disk image is needed.
        let guardian = PathGuard(allowedRoots: [URL(fileURLWithPath: "/")], protectedPaths: [])
        #expect(verdict(guardian, URL(fileURLWithPath: "/dev/null")) == .otherVolume)
    }
}

@Suite struct PathGuardProtectedTests {
    @Test func rejectsProtectedBelowAndContaining() throws {
        let layout = try Layout()
        let guardian = layout.guardian(protecting: [layout.modules])
        #expect(verdict(guardian, layout.modules) == .protected)
        #expect(verdict(guardian, layout.sandbox.path("root/app/node_modules/pkg")) == .protected)
        #expect(verdict(guardian, layout.sandbox.path("root/app")) == .protected)
    }

    @Test func leavesSiblingsAlone() throws {
        let layout = try Layout()
        try layout.sandbox.directory("root/app/node")
        try layout.sandbox.directory("root/app2")
        let guardian = layout.guardian(protecting: [layout.modules, layout.sandbox.path("root/missing")])
        #expect(verdict(guardian, layout.sandbox.path("root/app/node")) == .allowed)
        #expect(verdict(guardian, layout.sandbox.path("root/app2")) == .allowed)
    }

    @Test func ignoresCaseAndSystemLinks() throws {
        let layout = try Layout()
        let upper = layout.sandbox.path("root/APP/Node_Modules")
        #expect(verdict(layout.guardian(protecting: [upper]), layout.modules) == .protected)
        let physical = try resolved(layout.modules)
        #expect(verdict(layout.guardian(protecting: [physical]), layout.modules) == .protected)
        #expect(verdict(layout.guardian(protecting: [layout.modules]), physical) == .protected)
    }

    @Test func coversProtectedPathThatDoesNotExistYet() throws {
        let layout = try Layout()
        let future = try resolved(layout.modules).appendingPathComponent("later/keep")
        #expect(verdict(layout.guardian(protecting: [future]), layout.modules) == .protected)
    }

    @Test func followsProtectedLink() throws {
        let layout = try Layout()
        let alias = try layout.sandbox.link("alias", to: layout.sandbox.path("root/app"))
        #expect(verdict(layout.guardian(protecting: [alias]), layout.modules) == .protected)
    }

    @Test func rejectsFolderHoldingAProtectedLink() throws {
        let layout = try Layout()
        try layout.sandbox.directory("outside/data")
        let link = try layout.sandbox.link("root/app/node_modules/data", to: layout.sandbox.path("outside/data"))
        #expect(verdict(layout.guardian(protecting: [link]), layout.modules) == .protected)
    }

    @Test func rejectsFolderHoldingTheDestinationOfAProtectedLink() throws {
        let layout = try Layout()
        let alias = try layout.sandbox.link("alias", to: layout.sandbox.path("root/app/node_modules/pkg"))
        #expect(verdict(layout.guardian(protecting: [alias]), layout.modules) == .protected)
    }

    @Test func failsClosedWhenProtectedPathCannotBeRead() throws {
        let layout = try Layout()
        try layout.sandbox.directory("locked/inner")
        chmod(layout.sandbox.path("locked").path, 0)
        let guardian = layout.guardian(protecting: [layout.sandbox.path("locked/inner")])
        #expect(verdict(guardian, layout.modules) == .protected)
    }
}

@Suite struct PathGuardIdentityTests {
    @Test func describesTheLinkNotItsDestination() throws {
        let layout = try Layout()
        let link = try layout.sandbox.link("link", to: layout.modules)
        let linkIdentity = try PathGuard.identity(of: link)
        let targetIdentity = try PathGuard.identity(of: layout.modules)
        #expect(linkIdentity.inode != targetIdentity.inode)
        var info = stat()
        #expect(lstat(link.path, &info) == 0)
        #expect(linkIdentity.inode == UInt64(info.st_ino))
        let slashed = URL(fileURLWithPath: link.path + "/", isDirectory: true)
        #expect(try PathGuard.identity(of: slashed) == linkIdentity)
    }

    @Test func isStableUntilTheItemChanges() throws {
        let layout = try Layout()
        let before = try PathGuard.identity(of: layout.modules)
        #expect(try PathGuard.identity(of: layout.modules) == before)
        let decoded = try JSONDecoder().decode(FileIdentity.self, from: JSONEncoder().encode(before))
        #expect(decoded == before)
        Thread.sleep(forTimeInterval: 0.02)
        try layout.sandbox.file("root/app/node_modules/new")
        let after = try PathGuard.identity(of: layout.modules)
        #expect(after.inode == before.inode)
        #expect(after.changeTime > before.changeTime)
    }

    @Test func throwsForMissingItem() throws {
        let layout = try Layout()
        #expect(throws: GuardError.self) { try PathGuard.identity(of: layout.sandbox.path("gone")) }
    }
}
