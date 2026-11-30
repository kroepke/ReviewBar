import Foundation
import Testing
@testable import ReviewBarCore

@Suite struct ConfigStoreTests {
    private func url(_ contents: String? = nil, nested: Bool = false) -> URL {
        var dir = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-\(UUID().uuidString)")
        if nested { dir = dir.appendingPathComponent("a/b") }
        let file = dir.appendingPathComponent("config.json")
        if let contents {
            try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try! Data(contents.utf8).write(to: file)
        }
        return file
    }

    private func json(_ url: URL) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }

    @Test func missingFileIsFirstRun() {
        let load = ConfigStore(url: url()).load()
        #expect(load.config.teams == nil)
        #expect(load.problem == nil)
        #expect(load.config.watchedTeams == [])
    }

    @Test func emptyTeamsIsConfigured() {
        let load = ConfigStore(url: url(#"{"teams":[]}"#)).load()
        #expect(load.config.teams == [])
        #expect(load.problem == nil)
    }

    @Test func invalidJSONIsProblem() {
        let load = ConfigStore(url: url("not json")).load()
        #expect(load.problem == "not valid JSON")
        #expect(load.config.teams == nil)
    }

    @Test func wrongTypeIsProblem() {
        let load = ConfigStore(url: url(#"{"teams":"Graylog2/architecture"}"#)).load()
        #expect(load.problem == "\"teams\" has the wrong type")
    }

    @Test func problemMessageNamesPath() {
        let u = url("not json")
        let load = ConfigStore(url: u).load()
        #expect(load.problemMessage(path: u.path) == "config.json couldn't be read: not valid JSON — fix or delete \(u.path)")
    }

    @Test func customRefreshIsNotProblem() {
        let load = ConfigStore(url: url(#"{"refreshMinutes":2.5}"#)).load()
        #expect(load.config.refreshMinutes == 2.5)
        #expect(load.problem == nil)
    }

    @Test func savePreservesUnknownKeys() throws {
        let u = url(#"{"askMaxBudgetUSD":2,"x":{"y":1},"teams":["a/b"]}"#)
        let store = ConfigStore(url: u)
        var config = store.load().config
        config.teams = ["c/d"]
        try store.save(config)
        let obj = json(u)
        #expect((obj["askMaxBudgetUSD"] as? NSNumber)?.doubleValue == 2)
        #expect(((obj["x"] as? [String: Any])?["y"] as? NSNumber)?.intValue == 1)
        #expect(obj["teams"] as? [String] == ["c/d"])
    }

    @Test func saveRefusesBrokenFile() {
        let u = url("not json")
        let store = ConfigStore(url: u)
        #expect(throws: ConfigError.self) { try store.save(Config()) }
        #expect(String(decoding: try! Data(contentsOf: u), as: UTF8.self) == "not json")
    }

    @Test func saveCreatesDirectory() throws {
        let u = url(nested: true)
        var config = Config()
        config.teams = ["a/b"]
        try ConfigStore(url: u).save(config)
        #expect(json(u)["teams"] as? [String] == ["a/b"])
    }

    @Test func saveNilTeamsRemovesKey() throws {
        let u = url(#"{"teams":["a/b"],"refreshMinutes":5}"#)
        let store = ConfigStore(url: u)
        var config = store.load().config
        config.teams = nil
        try store.save(config)
        #expect(json(u)["teams"] == nil)
        #expect((json(u)["refreshMinutes"] as? NSNumber)?.doubleValue == 5)
    }

    @Test func saveDoesNotEscapeSlashes() throws {
        let u = url()
        var config = Config()
        config.teams = ["Graylog2/architecture"]
        try ConfigStore(url: u).save(config)
        let text = String(decoding: try Data(contentsOf: u), as: UTF8.self)
        #expect(text.contains("\"Graylog2/architecture\""))
    }
}
